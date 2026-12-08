require 'test_helper'
require 'active_support/core_ext/object/blank' # ScoutApm::Sampling uses blank?

# Real forks (in_child, in test_helper).
class AgentForkTest < Minitest::Test
  include TestAgents

  def setup
    super
    skip "needs fork()" unless Process.respond_to?(:fork)
  end

  # A preloading master (Puma preload_app!, Unicorn) boots the app and forks
  # workers, but never serves a request itself.
  def test_a_preloading_master_runs_no_agent_threads_and_its_worker_reports
    agent = build_agent('async_recording' => true)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.context.store.track_one!("Instance", "master", 1) # recorded while booting

    child = in_child do
      record_request(agent)
      # Recorded on the recorder thread.
      wait_until { metric_names(agent.context.store).include?("Controller/users/index") }
      {
        :reporting => agent.reporting?,
        :metrics_worker => agent.background_worker_running?,
        :recorder_thread => agent.context.recorder.running?,
        :metrics => metric_names(agent.context.store),
      }
    end

    assert child[:reporting]
    assert child[:metrics_worker], "the worker should report from its first request"
    assert child[:recorder_thread]
    assert_includes child[:metrics], "Controller/users/index"
    refute_includes child[:metrics], "Instance/master"

    assert_empty agent_threads(agent), "the master should run no agent threads"
    refute agent.reporting?
  end

  def test_a_child_of_a_reporting_process_drops_the_parents_metrics_and_errors
    agent = build_agent('errors_enabled' => true)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.ensure_reporting
    agent.context.store.track_one!("Instance", "parent", 1)
    agent.context.error_buffer.capture(StandardError.new("parent error"), {})
    parent_cpu = cpu_sampler(agent.context.store)
    forked_at = Time.now

    started = Time.now
    child = in_child do
      child_cpu = cpu_sampler(agent.context.store)
      {
        :metrics => metric_names(agent.context.store),
        :errors => agent.context.error_buffer.count,
        :fresh_cpu_sampler => !child_cpu.equal?(parent_cpu) && child_cpu.last_run >= forked_at,
        :reporting => agent.reporting?,
      }
    end
    fork_time = Time.now - started

    assert_empty child[:metrics]
    assert_equal 0, child[:errors]
    assert child[:fresh_cpu_sampler]
    refute child[:reporting], "the child reports only once it does work"

    assert agent.background_worker_running?
    assert agent.error_service_background_worker_running?
    assert_equal 1, agent.context.error_buffer.count
    assert_includes metric_names(agent.context.store), "Instance/parent"
    assert fork_time < 2, "fork took #{fork_time}s"
  end

  # Resque forks a child per job; the child reports through the parent.
  def test_a_resque_job_child_starts_no_threads
    agent = build_agent('errors_enabled' => true)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    ScoutApm::Remote::Recorder.any_instance.stubs(:post)

    child = in_child do
      agent.context.become_remote_client!("127.0.0.1", 7721)
      agent.context.error_buffer.capture(StandardError.new("job error"), {})
      record_request(agent, "Job", "SomeJob")
      { :threads => Thread.list.size }
    end

    assert_equal 1, child[:threads]
  end

  # The job forks (Process.fork, the parallel gem): what the grandchild
  # records goes to the Resque parent as well.
  def test_a_process_forked_from_a_resque_job_child_reports_through_the_parent
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)

    grandchild = in_child do
      agent.context.become_remote_client!("127.0.0.1", 7721)
      in_child do
        recorder = agent.context.recorder
        posted = 0
        recorder.define_singleton_method(:post) { |_message| posted += 1 }
        record_request(agent, "Job", "GrandchildJob")
        {
          :remote_client => agent.context.remote_client?,
          :store => agent.context.store.class,
          :recorder => recorder.class,
          :posted => posted,
        }
      end
    end

    assert grandchild[:remote_client]
    assert_equal ScoutApm::FakeStore, grandchild[:store]
    assert_equal ScoutApm::Remote::Recorder, grandchild[:recorder]
    assert_equal 1, grandchild[:posted]
  end

  # Started in the parent, on the thread that forks, and finished in both
  # (a fork without a block).
  def test_a_request_in_flight_when_its_thread_forks_is_recorded_only_by_the_parent
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    req = ScoutApm::RequestManager.lookup
    req.start_layer(ScoutApm::Layer.new("Controller", "users/inflight"))

    child = in_child do
      req.stop_layer
      { :metrics => metric_names(agent.context.store), :reporting => agent.reporting? }
    end
    req.stop_layer

    refute_includes child[:metrics], "Controller/users/inflight"
    refute child[:reporting], "the child shouldn't start reporting for it"
    assert_includes metric_names(agent.context.store), "Controller/users/inflight"
  end

  # The child drops the inherited request, so a job it starts inside one
  # (a fork without a block, mid-query) starts no reporting either.
  def test_a_child_starting_a_job_in_an_inherited_request_doesnt_start_reporting
    agent = build_agent
    ScoutApm::Agent.stubs(:instance).returns(agent)
    req = ScoutApm::RequestManager.lookup
    req.start_layer(ScoutApm::Layer.new("ActiveRecord", "SQL"))

    child = in_child do
      req.start_layer(ScoutApm::Layer.new("Job", "ForkedJob"))
      { :reporting => agent.reporting?, :metrics_worker => agent.background_worker_running? }
    end

    refute child[:reporting]
    refute child[:metrics_worker]
    refute agent.reporting?, "the parent saw no real request"
  end

  private

  def cpu_sampler(store)
    store.instance_variable_get(:@samplers).find { |s| s.is_a?(ScoutApm::Instruments::Process::ProcessCpu) }
  end
end
