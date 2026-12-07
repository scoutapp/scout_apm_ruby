require 'test_helper'
require 'open3'
require 'tmpdir'
require 'active_support/core_ext/object/blank' # ScoutApm::Sampling uses blank?

class AgentTest < Minitest::Test
  include TestAgents

  #############
  #  install  #
  #############

  def test_install_arms_the_agent_without_threads_or_network_calls
    agent = build_agent({ 'async_recording' => true }, false)
    agent.context.instance_variable_set(:@installed, false)
    ScoutApm::Config.stubs(:with_file).returns(agent.context.config)
    ScoutApm::Agent::Preconditions.any_instance.stubs(:check?).returns(true)
    agent.instrument_manager.stubs(:install!)
    agent.stubs(:install_background_job_integrations)
    agent.stubs(:install_app_server_integration)
    ScoutApm::Reporter.expects(:new).never
    Thread.expects(:new).never

    agent.install

    assert agent.context.started?
    refute agent.background_worker_running?
    assert_nil agent.context.recorder.thread
  end

  #######################
  #  ensure_reporting   #
  #######################

  def test_ensure_reporting_starts_one_worker_for_concurrent_callers
    agent = build_agent
    ScoutApm::PeriodicWork.expects(:new).once.returns(stub(:run => nil))

    results = 10.times.map { Thread.new { agent.ensure_reporting } }.map(&:value)

    assert results.all?
    assert agent.background_worker_running?
    assert agent.reporting?
  end

  def test_ensure_reporting_is_idempotent
    agent = build_agent
    ScoutApm::PeriodicWork.expects(:new).once.returns(stub(:run => nil))

    assert agent.ensure_reporting
    assert agent.ensure_reporting
  end

  def test_ensure_reporting_sends_the_startup_report_once
    agent = build_agent
    sends = Queue.new
    agent.define_singleton_method(:send_startup_report) { sends << :sent }

    agent.ensure_reporting
    wait_until { sends.size > 0 }
    stop_test_agent(agent) # the worker stops; start another
    assert agent.ensure_reporting
    sleep 0.1

    assert_equal 1, sends.size
  end

  # Puma or Unicorn workers of a preloading master, which never reported.
  def test_a_child_of_a_parent_that_never_reported_sends_a_startup_report
    agent = build_agent
    sends = Queue.new
    agent.define_singleton_method(:send_startup_report) { sends << :sent }

    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    assert agent.ensure_reporting
    wait_until { sends.size > 0 }

    assert_equal 1, sends.size
  end

  # A Resque job's child, or anything forked from a reporting process.
  def test_a_child_of_a_parent_that_sent_the_startup_report_sends_none
    agent = build_agent
    sends = Queue.new
    agent.define_singleton_method(:send_startup_report) { sends << :sent }
    agent.ensure_reporting
    wait_until { sends.size > 0 }
    stop_test_agent(agent) # threads don't survive a fork

    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    assert agent.ensure_reporting
    sleep 0.1

    assert_equal 1, sends.size
  end

  # A job with no startup hook can run for minutes; reporting shouldn't wait
  # for it to finish.
  def test_reporting_starts_when_the_first_request_or_job_starts
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.expects(:ensure_reporting).once.returns(true)

    req = ScoutApm::RequestManager.lookup
    req.start_layer(ScoutApm::Layer.new("Job", "LongJob"))
    req.start_layer(ScoutApm::Layer.new("Controller", "nested"))
  end

  def test_a_request_starts_when_reporting_raises
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.stubs(:ensure_reporting).raises("boom")
    logger = stub_everything
    agent.context.stubs(:logger).returns(logger)
    logger.expects(:debug).with { |message| message.include?("boom") }

    req = ScoutApm::RequestManager.lookup
    req.start_layer(ScoutApm::Layer.new("Controller", "users/index"))

    assert req.real_request?
  end

  def test_ensure_reporting_does_nothing_when_monitoring_is_off
    agent = build_agent('monitor' => false)
    Thread.expects(:new).never

    refute agent.ensure_reporting
  end

  def test_ensure_reporting_waits_for_the_app_to_boot
    agent = build_agent
    rails_app_initializing(agent)
    Thread.expects(:new).never

    refute agent.ensure_reporting
  end

  # The middleware calls this on every request, so it mustn't serialize them
  # while reporting can't start.
  def test_ensure_reporting_takes_no_lock_while_reporting_cannot_start
    agent = build_agent
    rails_app_initializing(agent)
    agent.instance_variable_get(:@reporting_mutex).expects(:synchronize).never

    refute agent.ensure_reporting
  end

  def test_ensure_reporting_does_nothing_in_a_remote_client
    agent = build_agent
    agent.context.become_remote_client!("127.0.0.1", 7721)
    Thread.expects(:new).never

    refute agent.ensure_reporting
  end

  def test_ensure_reporting_arms_an_agent_that_is_not_started
    agent = build_agent({}, false)
    agent.instrument_manager.expects(:install!)

    assert agent.ensure_reporting
    assert agent.context.started?
  end

  def test_ensure_reporting_starts_when_scout_was_installed_after_rails_initialized
    agent = build_agent
    rails_app_initializing(agent)

    with_rails_application(stub(:initialized? => true)) do
      assert agent.ensure_reporting
    end
  end

  # A Sinatra app with the rails gem in its bundle that never installs the
  # agent itself: its first request installs it and starts reporting.
  def test_a_request_starts_reporting_when_rails_has_no_app
    agent = build_agent({}, false)
    agent.context.instance_variable_set(:@installed, false)
    agent.context.instance_variable_set(:@booted, nil)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    ScoutApm::Config.stubs(:with_file).returns(agent.context.config)
    ScoutApm::Agent::Preconditions.any_instance.stubs(:check?).returns(true)
    agent.instrument_manager.stubs(:install!)
    agent.stubs(:install_background_job_integrations)
    agent.stubs(:install_app_server_integration)

    with_rails_application(nil) do
      req = ScoutApm::RequestManager.lookup
      req.start_layer(ScoutApm::Layer.new("Controller", "sinatra/index"))
      req.stop_layer
    end

    assert agent.context.installed?
    assert agent.reporting?
    assert agent.background_worker_running?
  end

  def test_rack_install_marks_the_app_booted
    agent = build_agent
    rails_app_initializing(agent)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    Thread.expects(:new).never

    ScoutApm::Rack.install!

    assert agent.context.booted?
  end

  # Apps that start the worker from their own hook, as older Puma
  # integrations did with on_worker_boot.
  def test_start_background_worker_reports_with_one_startup_report
    agent = build_agent
    sends = Queue.new
    agent.define_singleton_method(:send_startup_report) { sends << :sent }

    assert agent.start_background_worker
    assert agent.reporting?
    wait_until { sends.size > 0 }
    assert agent.start_background_worker
    sleep 0.1

    assert_equal 1, sends.size
  end

  def test_start_background_worker_predicate_is_kept_and_always_true
    assert_equal true, build_agent.start_background_worker?
  end

  def test_start_reports_from_this_process
    agent = build_agent

    agent.start

    assert agent.reporting?
    assert agent.background_worker_running?
    refute agent.error_service_background_worker_running?
  end

  ####################
  #  ThreadError     #
  ####################

  def test_thread_alloc_failure_is_logged_once_and_retried_after_a_delay
    agent = build_agent
    logger = stub_everything
    agent.context.stubs(:logger).returns(logger)
    logger.expects(:warn).once
    Thread.expects(:new).twice.raises(ThreadError.new("can't alloc thread"))

    refute agent.ensure_reporting # must not raise
    refute agent.ensure_reporting # within the delay: no attempt
    refute agent.background_worker_running?

    later = Time.now + 61
    Time.stubs(:now).returns(later)
    refute agent.ensure_reporting # retried, logged at debug
  end

  def test_a_forked_child_warns_about_its_own_thread_failure
    agent = build_agent
    logger = stub_everything
    agent.context.stubs(:logger).returns(logger)
    logger.expects(:warn).twice
    Thread.stubs(:new).raises(ThreadError.new("can't alloc thread"))
    refute agent.ensure_reporting

    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    refute agent.ensure_reporting
  end

  def test_a_failed_metrics_thread_does_not_hold_back_the_error_worker
    agent = build_agent('errors_enabled' => true)
    Thread.expects(:new).raises(ThreadError.new("can't alloc thread"))
    refute agent.ensure_reporting

    Thread.unstub(:new)
    assert agent.ensure_error_reporting
  end

  def test_a_forked_child_does_not_wait_out_its_parents_thread_failure
    agent = build_agent
    Thread.expects(:new).raises(ThreadError.new("can't alloc thread"))
    refute agent.ensure_reporting

    Thread.unstub(:new)
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    assert agent.ensure_reporting
  end

  def test_error_service_worker_survives_thread_alloc_failure
    agent = build_agent('errors_enabled' => true)
    Thread.stubs(:new).raises(ThreadError.new("can't alloc thread"))

    refute agent.ensure_error_reporting
    refute agent.error_service_background_worker_running?
  end

  # Otherwise the buffered errors would wait for the next error.
  def test_the_metrics_worker_retries_an_error_worker_that_failed_to_start
    agent = build_agent('errors_enabled' => true)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.ensure_reporting
    worker = agent.instance_variable_get(:@background_worker)
    wait_until { worker.instance_variable_get(:@task) }
    Thread.expects(:new).raises(ThreadError.new("can't alloc thread"))
    agent.context.error_buffer.capture(StandardError.new("boom"), {})
    refute agent.error_service_background_worker_running?

    Thread.unstub(:new)
    later = Time.now + 61
    Time.stubs(:now).returns(later)
    worker.run_once

    assert agent.error_service_background_worker_running?
  end

  ##################
  #  Error worker  #
  ##################

  def test_capturing_an_error_starts_the_error_worker_once
    agent = build_agent('errors_enabled' => true)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    ScoutApm::ErrorService::PeriodicWork.expects(:new).once.returns(stub(:run => nil))

    2.times { agent.context.error_buffer.capture(StandardError.new("boom"), {}) }

    assert agent.error_service_background_worker_running?
    refute agent.background_worker_running?
  end

  def test_capturing_an_error_with_errors_disabled_starts_nothing
    agent = build_agent('errors_enabled' => false)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    Thread.expects(:new).never

    agent.context.error_buffer.capture(StandardError.new("boom"), {})
  end

  ################
  #  Middleware  #
  ################

  def test_middleware_ensures_reporting_on_every_call
    agent = build_agent
    agent.ensure_reporting # reporting when the middleware is built
    ScoutApm::Agent.stubs(:instance).returns(agent)
    middleware = ScoutApm::Middleware.new(lambda { |env| [200, {}, ["ok"]] })
    agent.expects(:ensure_reporting).twice

    2.times { assert_equal 200, middleware.call({}).first }
  end

  def test_middleware_serves_the_request_when_reporting_raises
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.stubs(:ensure_reporting).raises("boom")

    assert_equal 200, ScoutApm::Middleware.new(lambda { |env| [200, {}, []] }).call({}).first
  end

  #################
  #  ExitHandler  #
  #################

  # Before the app's own at_exit hooks, which then run first. Registered even
  # when the agent defers its start until the first request.
  def test_install_registers_the_exit_handler_once
    agent = build_agent({}, false)
    agent.context.instance_variable_set(:@installed, false)
    ScoutApm::Config.stubs(:with_file).returns(agent.context.config)
    ScoutApm::Agent::Preconditions.any_instance.stubs(:check?).returns(false)
    agent.instrument_manager.stubs(:install!)
    agent.stubs(:install_background_job_integrations)
    agent.stubs(:install_app_server_integration)
    ScoutApm::Agent::ExitHandler.any_instance.expects(:install).once

    agent.install
    agent.install
    agent.ensure_reporting
  end

  def test_install_registers_no_exit_handler_when_monitoring_is_off
    agent = build_agent({ 'monitor' => false }, false)
    ScoutApm::Config.stubs(:with_file).returns(agent.context.config)
    agent.stubs(:install_background_job_integrations)
    agent.stubs(:install_app_server_integration)
    ScoutApm::Agent::ExitHandler.any_instance.expects(:install).never

    agent.install
  end

  # The exit handler is Scout's own at_exit hook. Run in a separate Ruby
  # process, since a forked test process would run Minitest's at_exit hook.
  def test_work_an_app_exit_hook_does_after_install_is_saved
    Dir.mktmpdir do |dir|
      script = File.join(dir, "app.rb")
      File.write(script, <<-RUBY)
        # Registered first, so it runs last: lists the jobs saved to layaway.
        at_exit do
          context = ScoutApm::Agent.instance.context
          jobs = Dir[File.join(#{dir.inspect}, "scout_*.data")].flat_map { |file|
            ScoutApm::LayawayFile.new(context, file).load.jobs.map(&:job_name)
          }
          puts "saved: \#{jobs.sort.join(",")}"
        end

        # ActiveSupport 6.1 needs Logger loaded first.
        require "logger"
        require "active_support"
        require "active_support/core_ext/object/blank"
        require "scout_apm"

        def run_job(name)
          req = ScoutApm::RequestManager.lookup
          req.start_layer(ScoutApm::Layer.new("Queue", "default"))
          req.start_layer(ScoutApm::Layer.new("Job", name))
          req.stop_layer
          req.stop_layer
        end

        # As a detected app server or job framework would.
        ScoutApm::Agent.instance.install(true)
        # The app's own hook, such as one that drains a thread pool.
        at_exit { run_job("DrainedJob") }
        run_job("MainJob")
      RUBY
      env = {
        "SCOUT_MONITOR" => "true",
        "SCOUT_KEY" => "test-key",
        "SCOUT_NAME" => "exit-order-test",
        # Nothing listens here: no data leaves the machine.
        "SCOUT_HOST" => "http://127.0.0.1:1",
        "SCOUT_ERRORS_HOST" => "http://127.0.0.1:1",
        "SCOUT_DATA_FILE" => dir,
        "SCOUT_LOG_FILE_PATH" => dir,
      }
      lib = File.expand_path("../../lib", __dir__)

      output, status = Open3.capture2e(env, RbConfig.ruby, "-I", lib, script)

      assert status.success?, output
      assert_includes output, "saved: DrainedJob,MainJob"
    end
  end

  # Database calls in an initializer record into the master's own store.
  def test_exit_handler_does_nothing_in_a_preloading_master_that_recorded_while_booting
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.context.store.track_one!("Instance", "boot", 1)
    agent.expects(:stop_background_worker).never
    logger = stub_everything
    agent.context.stubs(:logger).returns(logger)
    logger.expects(:info).never

    ScoutApm::Agent::ExitHandler.new(agent.context).send(:on_exit)

    refute agent.context.shutting_down?
  end

  def test_exit_handler_does_nothing_unless_this_process_reports
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.expects(:stop_background_worker).never
    logger = stub_everything
    agent.context.stubs(:logger).returns(logger)
    logger.expects(:info).never

    ScoutApm::Agent::ExitHandler.new(agent.context).send(:on_exit)

    refute agent.context.shutting_down?
  end

  def test_exit_handler_stops_the_worker_in_the_reporting_process
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.ensure_reporting
    agent.expects(:stop_background_worker)

    ScoutApm::Agent::ExitHandler.new(agent.context).send(:on_exit)

    assert agent.context.shutting_down?
  end

  # A child forked from a reporting process inherits its handler and store.
  def test_exit_handler_does_nothing_in_a_child_that_recorded_nothing
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.ensure_reporting
    agent.context.store
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    agent.expects(:stop_background_worker).never

    ScoutApm::Agent::ExitHandler.new(agent.context).send(:on_exit)
  end

  # Recorded inline because the worker's thread couldn't be created.
  def test_exit_handler_saves_what_a_process_that_isnt_reporting_recorded
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    Thread.expects(:new).raises(ThreadError.new("can't alloc thread"))
    refute agent.ensure_reporting
    agent.context.store.track_one!("Controller", "users/index", 1)
    agent.context.store.expects(:write_to_layaway)

    ScoutApm::Agent::ExitHandler.new(agent.context).send(:on_exit)

    assert agent.context.shutting_down?
  end

  def test_the_startup_report_is_skipped_once_the_process_is_exiting
    agent = build_agent
    agent.context.shutting_down!
    ScoutApm::AppServerLoad.expects(:new).never

    agent.send(:send_startup_report)
  end

  # The worker may be in the middle of a report to Scout.
  def test_stopping_waits_a_bounded_time_for_the_worker
    agent = build_agent
    agent.stubs(:send_startup_report)
    worker = ScoutApm::BackgroundWorker.new(agent.context, 0.01)
    ScoutApm::BackgroundWorker.stubs(:new).returns(worker)
    working, release = Queue.new, Queue.new
    work = Object.new
    work.define_singleton_method(:run) { working << true; release.pop }
    ScoutApm::PeriodicWork.stubs(:new).returns(work)
    agent.ensure_reporting
    working.pop
    thread = agent.instance_variable_get(:@background_worker_thread)
    thread.expects(:join).with(agent.stop_timeout)

    agent.stop_background_worker
  ensure
    thread.unstub(:join) if thread
    release << :go if release
  end

  # A short-lived process (a one-off job) would otherwise wait out the
  # report's timeouts at exit whenever Scout is slow or unreachable. The
  # report isn't interrupted, and the stopped worker doesn't start after it.
  def test_stopping_does_not_wait_for_the_startup_report
    agent = build_agent
    sending, release, sent = Queue.new, Queue.new, Queue.new
    agent.define_singleton_method(:send_startup_report) do
      sending << true
      release.pop
      sent << true
    end
    agent.ensure_reporting
    worker = agent.instance_variable_get(:@background_worker)
    thread = agent.instance_variable_get(:@background_worker_thread)
    sending.pop

    started = Time.now
    agent.stop_background_worker
    assert_operator Time.now - started, :<, 1

    worker.expects(:start).never
    release << true
    thread.join(2)
    assert_equal 1, sent.size
    refute thread.alive?
  end

  # A thread still sending the startup report when its worker was stopped
  # and a new one started.
  def test_a_thread_that_outlives_a_stop_does_not_run_the_new_workers_loop
    agent = build_agent
    sending, release, starts = Queue.new, Queue.new, Queue.new
    agent.define_singleton_method(:send_startup_report) do
      sending << true
      release.pop
    end
    workers = 2.times.map { ScoutApm::BackgroundWorker.new(agent.context) }
    workers.each do |worker|
      start = worker.method(:start)
      worker.define_singleton_method(:start) do |&task|
        starts << [worker, Thread.current]
        start.call(&task)
      end
    end
    ScoutApm::BackgroundWorker.stubs(:new).returns(*workers)
    agent.ensure_reporting
    old_thread = agent.instance_variable_get(:@background_worker_thread)
    sending.pop
    agent.stop_background_worker

    assert agent.ensure_reporting
    new_thread = agent.instance_variable_get(:@background_worker_thread)
    release << true
    old_thread.join(2)
    wait_until { starts.size > 0 }
    sleep 0.05

    assert_equal [[workers[1], new_thread]], starts.size.times.map { starts.pop }
  end

  def test_stopping_lets_the_periodic_work_in_progress_finish
    agent = build_agent
    agent.stubs(:send_startup_report)
    worker = ScoutApm::BackgroundWorker.new(agent.context, 0.01)
    ScoutApm::BackgroundWorker.stubs(:new).returns(worker)
    working, took = Queue.new, Queue.new
    work = Object.new
    work.define_singleton_method(:run) do
      working << true
      started = Time.now
      sleep 0.3
      took << Time.now - started
    end
    ScoutApm::PeriodicWork.stubs(:new).returns(work)
    agent.ensure_reporting
    working.pop

    agent.stop_background_worker

    assert_operator took.pop, :>=, 0.3
    refute agent.instance_variable_get(:@background_worker_thread).alive?
  end

  # Long enough for a report in progress to finish or time out.
  def test_stopping_waits_up_to_one_reports_timeouts
    assert_equal 16, build_agent.stop_timeout # 5s each, plus the margin
    agent = build_agent('connect_timeout' => 1, 'write_timeout' => 2, 'read_timeout' => 3)
    assert_equal 6 + ScoutApm::Agent::STOP_TIMEOUT_MARGIN, agent.stop_timeout
  end

  # Recorded inline because no worker was ever created.
  def test_stopping_saves_what_was_recorded_without_a_worker
    agent = build_agent
    agent.context.store.track_one!("Controller", "users/index", 1)
    agent.context.store.expects(:write_to_layaway).once

    agent.stop_background_worker
  end

  # A request inside ensure_reporting, about to create the worker, when the
  # process starts exiting.
  def test_no_worker_outlives_a_stop_that_races_a_start
    agent = build_agent
    inside, release = Queue.new, Queue.new
    start_metrics_worker = agent.method(:start_metrics_worker)
    agent.define_singleton_method(:start_metrics_worker) do |*args|
      inside << true
      release.pop
      start_metrics_worker.call(*args)
    end

    starter = Thread.new { agent.ensure_reporting }
    inside.pop
    stopper = Thread.new { agent.shutdown }
    sleep 0.05
    assert stopper.alive?, "stopping should wait for the start in progress"

    release << true
    starter.join
    stopper.join

    refute agent.background_worker_running?
  end

  private

  # Installed by the Railtie, before the Rails app's after_initialize.
  def rails_app_initializing(agent)
    agent.context.rails_managed!
    agent.context.instance_variable_set(:@booted, nil)
  end
end
