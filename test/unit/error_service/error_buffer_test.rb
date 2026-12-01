require "test_helper"

class ErrorBufferTest < Minitest::Test
  class FakeError < StandardError
  end

  def test_captures_and_stores_exceptions_and_env
    test_context = make_fake_context('errors_enabled' => true, 'errors_env_capture' => %w())
    ScoutApm::Agent.instance.stub(:context, test_context) do
      eb = ScoutApm::ErrorService::ErrorBuffer.new(test_context)
      eb.capture(ex, env)
      assert_equal 1, eb.count
    end
  end

  def test_drops_exceptions_when_errors_disabled
    test_context = make_fake_context('errors_enabled' => false, 'errors_env_capture' => %w())
    eb = ScoutApm::ErrorService::ErrorBuffer.new(test_context)
    eb.capture(ex, env)
    assert_equal 0, eb.count
  end

  def test_drops_ignored_exceptions_when_errors_enabled
    test_context = make_fake_context(
      'errors_enabled' => true,
      'errors_env_capture' => %w(),
      'errors_ignored_exceptions' => %w(ErrorBufferTest::FakeError)
    )
    eb = ScoutApm::ErrorService::ErrorBuffer.new(test_context)
    eb.capture(ex, env)
    assert_equal 0, eb.count
  end

  def test_drops_exceptions_ignored_by_callback
    test_context = make_fake_context('errors_enabled' => true, 'errors_env_capture' => %w())
    test_context.ignored_exceptions.add_callback { |e| e.message == "Ignore me" }
    ScoutApm::Agent.instance.stub(:context, test_context) do
      eb = ScoutApm::ErrorService::ErrorBuffer.new(test_context)
      eb.capture(ex("Ignore me"), env)
      eb.capture(ex, env)
      assert_equal 1, eb.count
    end
  end

  def test_drops_exceptions_by_default
    eb = ScoutApm::ErrorService::ErrorBuffer.new(context_with_default_config)
    eb.capture(ex, env)
    assert_equal 0, eb.count
  end

  def test_only_captures_relevant_environment
    config = make_fake_config(
      'errors_enabled' => true,
      'errors_env_capture' => %w(ANOTHER_HEADER),
      'collect_remote_ip' => true
    )

    test_context = ScoutApm::AgentContext.new().tap { |c| c.config = config }
    ScoutApm::Agent.instance.stub(:context, test_context) do
      eb = ScoutApm::ErrorService::ErrorBuffer.new(test_context)
      eb.capture(ex, env)
      exceptions = eb.instance_variable_get(:@error_records)
      assert_equal 1, exceptions.length

      exception = exceptions[0]
      expected_env_keys = [
        "REQUEST_METHOD",
        "ANOTHER_HEADER",
        "HTTP_X_FORWARDED_FOR",
        "HTTP_USER_AGENT",
        "HTTP_REFERER",
        "HTTP_ACCEPT_ENCODING",
        "HTTP_ORIGIN",
      ].to_set

      assert_equal expected_env_keys, exception.environment.keys.to_set
    end
  end

  #### Helpers

  # Built from ConfigDefaults alone, so SCOUT_* variables in the shell
  # running the suite can't change the result.
  def context_with_default_config
    ScoutApm::AgentContext.new.tap do |c|
      c.config = ScoutApm::Config.new(c, [ScoutApm::Config::ConfigDefaults.new, ScoutApm::Config::ConfigNull.new])
    end
  end

  def env
    {
      "REQUEST_METHOD" => "GET",
      "SERVER_NAME" => "localhost",
      "SERVER_PORT" => "3000",
      "PATH_INFO" => "/test",
      "HTTP_VERSION" => "HTTP/1.1",
      "HTTP_USER_AGENT" => "TestAgent",
      "HTTP_ACCEPT" => "text/html",
      "HTTP_HOST" => "localhost:3000",
      "HTTP_X_FORWARDED_FOR" => "123.345.67.89",
      "HTTP_X_FORWARDED_PROTO" => "http",
      "rack.url_scheme" => "http",
      "REMOTE_ADDR" => "123.345.67.89",
      "ANOTHER_HEADER" => "value",
      "HTTP_REFERER" => "http://example.com",
      "HTTP_ACCEPT_ENCODING" => "gzip, deflate",
      "HTTP_ORIGIN" => "http://example.com",
    }
  end

  def ex(msg="Whoops")
    FakeError.new(msg)
  end

  def test_user_context_is_flattened_with_user_prefix
    config = make_fake_config(
      'errors_enabled' => true,
      'errors_env_capture' => %w()
    )
    test_context = ScoutApm::AgentContext.new().tap { |c| c.config = config }
    
    ScoutApm::Agent.instance.stub(:context, test_context) do
      eb = ScoutApm::ErrorService::ErrorBuffer.new(test_context)
      
      # Set user context using add_user
      ScoutApm::Context.add_user(id: 2)
      # Set extra context using add
      ScoutApm::Context.add(organization: 3)
      
      eb.capture(ex, env)
      exceptions = eb.instance_variable_get(:@error_records)
      
      assert_equal 1, exceptions.length
      exception = exceptions[0]
      
      # User context should be flattened with "user_" prefix
      assert_equal 2, exception.context["user_id"]
      # Extra context should remain as-is
      assert_equal 3, exception.context[:organization]
      
      # Should NOT have nested :user key
      refute exception.context.key?(:user)
    end
  end
end