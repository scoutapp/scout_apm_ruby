require "test_helper"
require "active_support/core_ext/object/blank" # ScoutApm::Sampling uses blank?

require "scout_apm/agent_context"

class AgentContextTest < Minitest::Test
  def test_bootstrap_logger_uses_scout_log_level
    original_log_level = ENV["SCOUT_LOG_LEVEL"]
    ENV["SCOUT_LOG_LEVEL"] = "error"

    assert_equal ::Logger::ERROR, ScoutApm::AgentContext.new.logger.log_level
  ensure
    ENV["SCOUT_LOG_LEVEL"] = original_log_level
  end

  def test_has_error_service_ignored_exceptions
    context = ScoutApm::AgentContext.new
    assert ScoutApm::ErrorService::IgnoredExceptions, context.ignored_exceptions.class
  end

  def test_has_error_buffer
    context = ScoutApm::AgentContext.new
    assert ScoutApm::ErrorService::ErrorBuffer, context.error_buffer.class
  end


  class TestPolicy
    def call(req); 1; end
    def stored!(req); end
  end

  def test_customize_slow_request_policy
    context = ScoutApm::AgentContext.new
    assert 4, context.slow_request_policy.policies

    context.slow_request_policy.add(TestPolicy.new)
    assert 5, context.slow_request_policy.policies
  end

  def test_remote_client_uses_parent_token_and_port
    context = ScoutApm::AgentContext.new
    server = stub(:start => true, :port => 54321)
    ScoutApm::Remote::Server.expects(:new).with { |_bind, port, _router, _logger, token|
      port == 7721 && token.is_a?(String) && token.length == 64
    }.returns(server)

    context.start_remote_server!("127.0.0.1", 7721)
    token = context.instance_variable_get(:@remote_token)

    ScoutApm::Remote::Recorder.expects(:new).with("127.0.0.1", 54321, anything, token)
    context.become_remote_client!("127.0.0.1", 7721)
  end

  def test_remote_server_binds_a_free_port_when_configured_port_is_in_use
    context = ScoutApm::AgentContext.new
    busy = stub(:port => 7721)
    busy.stubs(:start).raises(Errno::EADDRINUSE)
    free = stub(:start => true, :port => 54321)

    ScoutApm::Remote::Server.expects(:new).with { |_b, port, *| port == 7721 }.returns(busy)
    ScoutApm::Remote::Server.expects(:new).with { |_b, port, *| port == 0 }.returns(free)

    context.start_remote_server!("127.0.0.1", 7721)

    ScoutApm::Remote::Recorder.expects(:new).with("127.0.0.1", 54321, anything, anything)
    context.become_remote_client!("127.0.0.1", 7721)
  end

  def test_remote_server_is_only_started_once
    context = ScoutApm::AgentContext.new
    server = stub(:start => true, :port => 7721, :started? => true)
    ScoutApm::Remote::Server.expects(:new).once.returns(server)

    context.start_remote_server!("127.0.0.1", 7721)
    context.start_remote_server!("127.0.0.1", 7721)
  end
  ##############
  #  Booting   #
  ##############

  def test_not_booted_while_the_rails_app_initializes
    context = ScoutApm::AgentContext.new

    with_rails_application(stub(:initialized? => false)) do
      refute context.booted?
    end
  end

  # scout_apm required, or installed by hand, after Rails finished
  # initializing: the Railtie's after_initialize never runs.
  def test_booted_once_the_rails_app_has_initialized
    context = ScoutApm::AgentContext.new

    with_rails_application(stub(:initialized? => true)) do
      assert context.booted?
    end
  end

  # A Sinatra or plain Rack app whose bundle loads the rails gem, whether or
  # not it installs the agent itself.
  def test_booted_when_rails_has_no_app
    context = ScoutApm::AgentContext.new

    with_rails_application(nil) do
      assert context.booted?
      context.installed!
      assert context.booted?
    end
  end

  # Defined in config/application.rb, and still initializing.
  def test_not_booted_while_a_rails_app_is_defined_but_not_initialized
    context = ScoutApm::AgentContext.new

    with_rails_application(stub(:initialized? => false)) do
      refute context.booted?
    end
  end

  # Not memoized: Rails defines its app after the bundle loads.
  def test_booted_with_no_rails_app_is_not_kept_once_one_is_defined
    context = ScoutApm::AgentContext.new

    with_rails_application(nil) { assert context.booted? }
    with_rails_application(stub(:initialized? => false)) { refute context.booted? }
  end

  # Installed by the Railtie while the app is still being set up
  # (Bundler.require), before its after_initialize.
  def test_not_booted_when_the_railtie_installed_until_the_app_initializes
    context = ScoutApm::AgentContext.new
    context.rails_managed!
    context.installed!

    with_rails_application(nil) do
      refute context.booted?
    end
    with_rails_application(stub(:initialized? => false)) do
      refute context.booted?
    end
    context.booted!
    assert context.booted?
  end

  ##############
  #  Forking   #
  ##############

  PER_PROCESS_STATE = [
    :store, :recorder, :error_buffer, :request_histograms,
    :request_histograms_by_time, :auto_instruments_layer_histograms,
    :transaction_time_consumed,
  ]

  # What a forked child shares with its parent: configuration, the app's
  # setup, and the lifecycle flags. process_start_time isn't reset yet.
  SHARED_ACROSS_FORK = [
    :@config, :@logger, :@environment, :@extensions, :@fork_mutex,
    :@process_start_time, :@sampling, :@ignored_uris, :@ignored_exceptions,
    :@slow_request_policy, :@slow_job_policy, :@layaway,
    :@installed, :@started, :@booted, :@rails_managed, :@shutting_down,
    :@remote_server, :@remote_token, :@remote_client,
  ]

  LAZY_GETTERS = [
    :config, :logger, :environment, :extensions, :process_start_time,
    :sampling, :ignored_uris, :ignored_exceptions, :slow_request_policy,
    :slow_job_policy, :layaway, :store, :recorder, :error_buffer,
    :request_histograms, :request_histograms_by_time,
    :auto_instruments_layer_histograms, :transaction_time_consumed,
  ]

  # Covers the instance variables the getters above populate: one of those
  # a forked child keeps fails here until it is reset, or listed as shared.
  def test_a_forked_child_replaces_everything_it_doesnt_share
    context = ScoutApm::AgentContext.new
    context.config = ScoutApm::Config.new(context, [
      FakeConfigOverlay.new('errors_enabled' => true, 'async_recording' => true),
      ScoutApm::Config::ConfigDefaults.new,
      ScoutApm::Config::ConfigNull.new,
    ])
    context.installed!
    context.started!
    context.booted!
    LAZY_GETTERS.each { |name| context.send(name) }
    inherited = context.instance_variables.map { |name| [name, context.instance_variable_get(name)] }

    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    context.check_fork!
    LAZY_GETTERS.each { |name| context.send(name) }

    kept = inherited.select { |name, value|
      !SHARED_ACROSS_FORK.include?(name) && context.instance_variable_get(name).equal?(value)
    }.map(&:first)
    assert_empty kept, "a forked child kept these; reset them in reset_process_state, or list them as shared"
    assert_includes inherited.map(&:first), :@store
  end

  def test_a_forked_child_drops_everything_the_parent_collected
    context = make_fake_context('errors_enabled' => true)
    parent = PER_PROCESS_STATE.map { |name| context.send(name) }

    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)

    # Whichever getter the child touches first resets all of them.
    PER_PROCESS_STATE.reverse.zip(parent.reverse).each do |name, inherited|
      refute_same inherited, context.send(name), "#{name} was inherited"
    end
  end

  # Added in an initializer, in a preloading master that forks its workers
  # or a Resque parent that forks a child per job.
  def test_a_forked_child_keeps_the_slow_policies_the_app_added
    context = make_fake_context({})
    context.slow_request_policy.add(TestPolicy.new)
    context.slow_job_policy.add(TestPolicy.new)
    request_policy, job_policy = context.slow_request_policy, context.slow_job_policy

    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    context.check_fork!
    assert_same request_policy, context.slow_request_policy
    assert_same job_policy, context.slow_job_policy

    Process.stubs(:pid).returns(child_pid + 1)
    context.become_remote_client!("127.0.0.1", 7721)
    assert_same request_policy, context.slow_request_policy
    assert_same job_policy, context.slow_job_policy
    assert_equal 5, context.slow_request_policy.policies.size
  end

  def test_the_same_process_keeps_its_store
    context = make_fake_context({})
    store = context.store

    assert_same store, context.store
  end

  def test_a_remote_client_keeps_its_fake_store_and_remote_recorder
    context = make_fake_context({})
    context.store # set up in the parent
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)

    context.become_remote_client!("127.0.0.1", 7721)

    assert context.remote_client?
    assert_kind_of ScoutApm::FakeStore, context.store
    assert_kind_of ScoutApm::Remote::Recorder, context.recorder
  end

  def test_a_remote_client_drops_the_parents_errors
    context = make_fake_context('errors_enabled' => true)
    context.error_buffer.instance_variable_get(:@error_records) << :parent_error
    histograms = context.request_histograms
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)

    context.become_remote_client!("127.0.0.1", 7721)

    assert_equal 0, context.error_buffer.count
    refute_same histograms, context.request_histograms
  end

  # Two first requests racing after a fork must record into the same store,
  # or one request's metrics land in a store that is never reported.
  def test_concurrent_first_callers_after_a_fork_share_one_store
    context = make_fake_context({})
    context.store
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    store = ScoutApm::Store.new(context)
    ScoutApm::Store.expects(:new).once.with { |_| sleep 0.05; true }.returns(store)

    stores = 2.times.map { Thread.new { context.store } }.map(&:value)

    assert_same stores[0], stores[1]
  end

  def test_concurrent_first_callers_after_a_fork_share_one_error_buffer
    context = make_fake_context('errors_enabled' => true)
    context.error_buffer
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    buffer = ScoutApm::ErrorService::ErrorBuffer.new(context)
    ScoutApm::ErrorService::ErrorBuffer.expects(:new).once.with { |_| sleep 0.05; true }.returns(buffer)

    buffers = 2.times.map { Thread.new { context.error_buffer } }.map(&:value)

    assert_same buffers[0], buffers[1]
  end

  def test_concurrent_first_callers_after_a_fork_share_one_recorder
    context = make_fake_context('async_recording' => true)
    context.recorder
    child_pid = Process.pid + 1
    Process.stubs(:pid).returns(child_pid)
    recorder = ScoutApm::BackgroundRecorder.new(context)
    ScoutApm::RecorderFactory.expects(:build).once.with { |_| sleep 0.05; true }.returns(recorder)

    recorders = 2.times.map { Thread.new { context.recorder } }.map(&:value)

    assert_same recorders[0], recorders[1]
  end

  def test_async_recorder_has_no_thread_until_the_first_request
    context = make_fake_context('async_recording' => true)

    assert_kind_of ScoutApm::BackgroundRecorder, context.recorder
    assert_nil context.recorder.thread
  end
end
