require 'test_helper'

class BackgroundWorkerTest < Minitest::Test
  include TestAgents # for wait_until

  def setup
    super
    @context = ScoutApm::AgentContext.new
  end

  # Waiting for its next run, a minute away.
  def test_stop_wakes_a_waiting_worker
    worker = ScoutApm::BackgroundWorker.new(@context)
    ran = false
    thread = Thread.new { worker.start { ran = true } }
    wait_until { thread.status == "sleep" }

    worker.stop

    assert thread.join(1), "the worker should stop well before its next run"
    refute ran
    refute worker.running?
  ensure
    thread.kill if thread
  end

  def test_runs_the_task_every_period_until_stopped
    worker = ScoutApm::BackgroundWorker.new(@context, 0.01)
    runs = Queue.new
    thread = Thread.new { worker.start { runs << true } }
    3.times { runs.pop }

    worker.stop

    assert thread.join(1)
  ensure
    thread.kill if thread
  end
end
