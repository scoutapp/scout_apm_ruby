require 'test_helper'

require 'scout_apm/reporter'

class ReporterTest < Minitest::Test
  FakeContext = Struct.new(:config)

  def setup
    @context = ScoutApm::AgentContext.new
  end

  # Build a Config with the given overrides taking precedence, but still
  # backed by the real defaults & coercions.
  def config_with(overrides = {})
    overlays = [
      FakeConfigOverlay.new(overrides),
      ScoutApm::Config::ConfigDefaults.new,
      ScoutApm::Config::ConfigNull.new,
    ]
    ScoutApm::Config.new(@context, overlays)
  end

  def reporter_for(overrides = {})
    @context.config = config_with(overrides)
    ScoutApm::Reporter.new(@context, :checkin)
  end

  def https_uri
    URI.parse("https://checkin.scoutapp.com/apps/checkin.scout")
  end

  # Net::HTTP#write_timeout= only exists on Ruby 2.6+.
  def skip_unless_write_timeout_supported
    skip "Net::HTTP#write_timeout= requires Ruby 2.6+" unless Net::HTTP.method_defined?(:write_timeout=)
  end

  def with_env(vars)
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    vars.each_key { |k| ENV.delete(k) }
  end

  def test_http_does_not_set_ca_file_when_default_is_nil
    config = FakeConfigOverlay.new('ssl_cert_file' => nil)
    reporter = ScoutApm::Reporter.new(FakeContext.new(config), :checkin)
    Net::HTTP.any_instance.expects(:ca_file=).never

    http = reporter.send(:http, URI.parse('https://example.com'))

    assert http.use_ssl?
    assert_equal ScoutApm::Reporter::VERIFY_MODE, http.verify_mode
  end

  def test_http_uses_explicit_ca_file
    config = FakeConfigOverlay.new('ssl_cert_file' => '/tmp/custom-ca.pem')
    reporter = ScoutApm::Reporter.new(FakeContext.new(config), :checkin)
    Net::HTTP.any_instance.expects(:ca_file=).with('/tmp/custom-ca.pem')

    reporter.send(:http, URI.parse('https://example.com'))
  end

  def test_sets_default_timeouts_on_http_connection
    http = reporter_for.send(:http, https_uri)

    assert_equal 5, http.open_timeout
    assert_equal 5, http.read_timeout
  end

  def test_sets_default_write_timeout_on_http_connection
    skip_unless_write_timeout_supported
    http = reporter_for.send(:http, https_uri)

    assert_equal 5, http.write_timeout
  end

  def test_honors_configured_timeouts
    http = reporter_for('connect_timeout' => 2, 'read_timeout' => 3).send(:http, https_uri)

    assert_equal 2, http.open_timeout
    assert_equal 3, http.read_timeout
  end

  def test_honors_configured_write_timeout
    skip_unless_write_timeout_supported
    http = reporter_for('write_timeout' => 4).send(:http, https_uri)

    assert_equal 4, http.write_timeout
  end

  def test_coerces_string_timeouts_from_env
    http = reporter_for('connect_timeout' => "7", 'read_timeout' => "8").send(:http, https_uri)

    assert_equal 7, http.open_timeout
    assert_equal 8, http.read_timeout
  end

  def test_allows_fractional_timeouts
    http = reporter_for('connect_timeout' => "0.5", 'read_timeout' => 2.5).send(:http, https_uri)

    assert_in_delta 0.5, http.open_timeout
    assert_in_delta 2.5, http.read_timeout
  end

  def test_invalid_timeouts_from_env_fall_back_to_defaults
    env = {
      'SCOUT_READ_TIMEOUT' => 'abc',
      'SCOUT_CONNECT_TIMEOUT' => '0',
      'SCOUT_WRITE_TIMEOUT' => '-1',
    }
    with_env(env) do
      @context.config = ScoutApm::Config.without_file(@context)
      http = ScoutApm::Reporter.new(@context, :checkin).send(:http, https_uri)

      assert_equal 5, http.open_timeout
      assert_equal 5, http.read_timeout
      assert_equal 5, http.write_timeout if http.respond_to?(:write_timeout)
    end
  end

  def test_sets_timeouts_for_plain_http_endpoints_too
    http = reporter_for.send(:http, URI.parse("http://checkin.scoutapp.com/apps/checkin.scout"))

    refute http.use_ssl?
    assert_equal 5, http.open_timeout
    assert_equal 5, http.read_timeout
    assert_equal 5, http.write_timeout if http.respond_to?(:write_timeout)
  end

  # Lets a caller tell a report cut off while connecting (nothing sent)
  # from one cut off while sending.
  def test_report_calls_the_block_once_connected_before_writing_the_payload
    server = TCPServer.new('127.0.0.1', 0)
    events = Queue.new
    accepting = Thread.new do
      client = server.accept
      client.gets # the request line
      events << :received
      length = 0
      while (line = client.gets) && line != "\r\n"
        length = line.split(':').last.to_i if line =~ /\Acontent-length:/i
      end
      client.read(length)
      client.write "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK"
      client.close
    end
    reporter = reporter_for('host' => "http://127.0.0.1:#{server.addr[1]}", 'key' => 'test-key', 'name' => 'test-app')
    reporter.context.environment.stubs(:application_name).returns('test-app')

    reporter.report("payload") { events << :sending }
    accepting.join(5)

    assert_equal [:sending, :received], events.size.times.map { events.pop }
  ensure
    server.close if server
  end

  def test_report_doesnt_call_the_block_when_it_cant_connect
    server = TCPServer.new('127.0.0.1', 0)
    port = server.addr[1]
    server.close # nothing listens on the port now
    reporter = reporter_for('host' => "http://127.0.0.1:#{port}", 'key' => 'test-key')
    reporter.context.environment.stubs(:application_name).returns('test-app')
    called = false

    reporter.report("payload") { called = true }

    refute called
  end
end
