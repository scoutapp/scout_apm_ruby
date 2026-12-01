require 'test_helper'
require 'scout_apm/background_job_integrations/shoryuken'

class ShoryukenTest < Minitest::Test
  ShoryukenIntegration = ScoutApm::BackgroundJobIntegrations::Shoryuken
  ShoryukenMiddleware = ScoutApm::BackgroundJobIntegrations::ShoryukenMiddleware

  class IgnoredJobError < StandardError; end

  def test_middleware_call_job_exception_with_error_monitoring
    # Test that error buffer is called on exception
    fake_request = mock
    fake_request.expects(:annotate_request)
    fake_request.expects(:start_layer).twice
    fake_request.expects(:stop_layer).twice  
    fake_request.expects(:error!)

    fake_context = mock
    fake_error_buffer = mock
    fake_context.expects(:error_buffer).returns(fake_error_buffer)
    
    expected_env = {
      :custom_controller => "TestWorker",
      :custom_action => "test-queue"
    }
    fake_error_buffer.expects(:capture).with(kind_of(RuntimeError), expected_env)

    ScoutApm::RequestManager.stubs(:lookup).returns(fake_request)
    ScoutApm::Agent.instance.expects(:context).returns(fake_context)

    worker_instance = mock
    mock_class = mock
    mock_class.expects(:to_s).twice.returns("TestWorker")
    worker_instance.expects(:class).twice.returns(mock_class)
    queue = "test-queue"
    msg = mock
    msg.expects(:attributes).returns({'SentTimestamp' => '1534873927868'})
    body = {}

    assert_raises RuntimeError do
      ShoryukenMiddleware.new.call(worker_instance, queue, msg, body) do
        raise RuntimeError, "Job failed"
      end
    end
  end

  def test_middleware_call_activejob_wrapper
    # Test ActiveJob job class extraction
    fake_request = mock
    fake_request.expects(:annotate_request)
    fake_request.expects(:start_layer).twice
    fake_request.expects(:stop_layer).twice
    fake_request.expects(:error!)

    fake_context = mock
    fake_error_buffer = mock
    fake_context.expects(:error_buffer).returns(fake_error_buffer)
    
    expected_env = {
      :custom_controller => "MyRealJob",  # Should extract from body
      :custom_action => "priority-queue"
    }
    fake_error_buffer.expects(:capture).with(kind_of(RuntimeError), expected_env)

    ScoutApm::RequestManager.stubs(:lookup).returns(fake_request)
    ScoutApm::Agent.instance.expects(:context).returns(fake_context)

    worker_instance = mock
    mock_class = mock
    mock_class.expects(:to_s).returns("ActiveJob::QueueAdapters::ShoryukenAdapter::JobWrapper")
    worker_instance.expects(:class).returns(mock_class)
    queue = "priority-queue"
    msg = mock
    msg.expects(:attributes).returns({'SentTimestamp' => '1534873927868'})
    body = { "job_class" => "MyRealJob" }

    assert_raises RuntimeError do
      ShoryukenMiddleware.new.call(worker_instance, queue, msg, body) do
        raise RuntimeError, "ActiveJob failed"
      end
    end
  end

  def test_middleware_call_job_exception_with_errors_disabled
    # With errors_enabled false, a failing job leaves the buffer empty
    fake_request = stub_everything
    ScoutApm::RequestManager.stubs(:lookup).returns(fake_request)

    test_context = make_fake_context('errors_enabled' => false, 'errors_env_capture' => %w())
    ScoutApm::Agent.instance.stubs(:context).returns(test_context)

    msg = stub(:attributes => {'SentTimestamp' => '1534873927868'})

    assert_raises RuntimeError do
      ShoryukenMiddleware.new.call(Object.new, "test-queue", msg, {}) do
        raise RuntimeError, "Job failed"
      end
    end

    assert_equal 0, test_context.error_buffer.count
  end

  def test_middleware_call_job_exception_ignored_with_errors_enabled
    # An exception on errors_ignored_exceptions leaves the buffer empty
    fake_request = stub_everything
    ScoutApm::RequestManager.stubs(:lookup).returns(fake_request)

    test_context = make_fake_context(
      'errors_enabled' => true,
      'errors_env_capture' => %w(),
      'errors_ignored_exceptions' => %w(ShoryukenTest::IgnoredJobError)
    )
    ScoutApm::Agent.instance.stubs(:context).returns(test_context)

    msg = stub(:attributes => {'SentTimestamp' => '1534873927868'})

    assert_raises IgnoredJobError do
      ShoryukenMiddleware.new.call(Object.new, "test-queue", msg, {}) do
        raise IgnoredJobError, "Job failed"
      end
    end

    assert_equal 0, test_context.error_buffer.count
  end
end
