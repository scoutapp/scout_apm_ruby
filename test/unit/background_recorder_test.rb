require 'test_helper'

class BackgroundRecorderTest < Minitest::Test
  def setup
    super
    @context = make_fake_context({})
    @context.booted!
    @recorder = ScoutApm::BackgroundRecorder.new(@context)
  end

  def teardown
    @recorder.stop
    super
  end

  def test_records_a_request_that_is_not_real_inline
    request = stub(:real_request? => false)
    request.expects(:record!)
    Thread.expects(:new).never

    @recorder.record!(request)

    assert_nil @recorder.thread
  end

  def test_a_real_request_starts_the_thread
    recorded = Queue.new
    request = stub(:real_request? => true)
    request.stubs(:record!).with { recorded << :done; true }

    @recorder.record!(request)

    assert @recorder.running?
    assert_equal :done, recorded.pop
  end

  def test_records_inline_when_the_thread_cannot_be_created
    request = stub(:real_request? => true)
    request.expects(:record!)
    Thread.stubs(:new).raises(ThreadError.new("can't alloc thread"))

    @recorder.record!(request) # must not raise

    refute @recorder.running?
  end

  def test_waits_before_trying_to_create_the_thread_again
    request = stub(:real_request? => true)
    request.expects(:record!).twice
    Thread.expects(:new).once.raises(ThreadError.new("can't alloc thread"))

    2.times { @recorder.record!(request) }
  end

  # Nothing recorded while the app boots (in a preloading master, say)
  # leaves a thread behind.
  def test_records_inline_until_the_app_has_booted
    @context.instance_variable_set(:@booted, nil)
    request = stub(:real_request? => true)
    request.expects(:record!)
    Thread.expects(:new).never

    @recorder.record!(request)
  end

  def test_records_inline_while_shutting_down
    @context.shutting_down!
    request = stub(:real_request? => true)
    request.expects(:record!)
    Thread.expects(:new).never

    @recorder.record!(request)
  end
end
