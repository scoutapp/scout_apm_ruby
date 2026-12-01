require "test_helper"

class ErrorServiceTest < Minitest::Test
  class FakeError < StandardError
  end

  def test_capture_buffers_exception_with_params_when_enabled
    with_context('errors_enabled' => true) do |test_context|
      ScoutApm::ErrorService.capture(FakeError.new("Whoops"), "REQUEST_METHOD" => "GET")

      records = test_context.error_buffer.get_and_reset_error_records
      assert_equal 1, records.length
      assert_equal "ErrorServiceTest::FakeError", records[0].exception_class
      assert_equal "GET", records[0].environment["REQUEST_METHOD"]
    end
  end

  def test_capture_without_params_when_enabled
    with_context('errors_enabled' => true) do |test_context|
      ScoutApm::ErrorService.capture(FakeError.new("Whoops"))

      assert_equal 1, test_context.error_buffer.count
    end
  end

  def test_capture_sets_backtrace_on_unraised_exception
    with_context('errors_enabled' => true) do |test_context|
      ScoutApm::ErrorService.capture(FakeError.new("Whoops"))

      records = test_context.error_buffer.get_and_reset_error_records
      assert_equal 1, records.length
      refute_nil records[0].trace
      refute_empty records[0].trace
    end
  end

  def test_capture_skips_ignored_exceptions
    with_context('errors_enabled' => true, 'errors_ignored_exceptions' => %w(ErrorServiceTest::FakeError)) do |test_context|
      ScoutApm::ErrorService.capture(FakeError.new("Whoops"))

      assert_equal 0, test_context.error_buffer.count
    end
  end

  def test_capture_does_nothing_when_disabled
    with_context('errors_enabled' => false) do |test_context|
      ScoutApm::ErrorService.capture(FakeError.new("Whoops"))

      assert_equal 0, test_context.error_buffer.count
    end
  end

  private

  def with_context(values)
    config = make_fake_config({ 'errors_env_capture' => %w(REQUEST_METHOD) }.merge(values))
    test_context = ScoutApm::AgentContext.new.tap { |c| c.config = config }
    ScoutApm::Agent.instance.stub(:context, test_context) do
      yield test_context
    end
  end
end
