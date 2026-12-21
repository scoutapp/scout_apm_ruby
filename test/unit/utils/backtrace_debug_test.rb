require 'test_helper'
require 'tempfile'

class BacktraceDebugTest < Minitest::Test
  Debug = ScoutApm::Utils::BacktraceDebug

  def setup
    @file = Tempfile.new("bt-debug")
    @env = ENV.to_h.slice('SCOUT_BACKTRACE_DEBUG', 'SCOUT_BACKTRACE_DEBUG_FILE', 'SCOUT_BACKTRACE_DEBUG_LIMIT')
    ENV['SCOUT_BACKTRACE_DEBUG'] = 'true'
    ENV['SCOUT_BACKTRACE_DEBUG_FILE'] = @file.path
    Debug.reset!
  end

  def teardown
    %w[SCOUT_BACKTRACE_DEBUG SCOUT_BACKTRACE_DEBUG_FILE SCOUT_BACKTRACE_DEBUG_LIMIT].each { |k| ENV.delete(k) }
    @env.each { |k, v| ENV[k] = v }
    Debug.reset!
    @file.close!
  end

  def events
    File.readlines(@file.path).map { |l| JSON.parse(l) }
  end

  def layer(type: "ActiveRecord", name: "User/find", exclusive: 1.0, backtrace: nil)
    stub(type: type, name: name, total_exclusive_time: exclusive, backtrace: backtrace)
  end

  def test_off_unless_the_env_var_is_set
    ENV.delete('SCOUT_BACKTRACE_DEBUG')
    Debug.reset!
    assert_equal false, Debug.enabled?
  end

  def test_logs_the_environment_once_then_each_event
    request = stub(backtrace_skip_reason: "under_threshold")
    Debug.decision(request, layer(backtrace: ["a", "b"]), true, 0.5)
    Debug.decision(request, layer(exclusive: 0.9), false, 0.5)

    names = events.map { |e| e["event"] }
    assert_equal ["environment", "decision", "decision"], names
    env = events.first
    assert_equal RUBY_VERSION, env["ruby_version"]
    assert_equal ScoutApm::VERSION, env["scout_apm_version"]
    assert_equal RUBY_VERSION >= "3.4", env["ruby34_frame_format"]
    assert_equal({ "captured" => true, "reason" => "slow", "raw_frames" => 2 }, events[1].slice("captured", "reason", "raw_frames"))
    assert_equal({ "captured" => false, "reason" => "under_threshold" }, events[2].slice("captured", "reason"))
  end

  def test_skips_fast_uncaptured_layers_and_controller_layers
    request = stub(backtrace_skip_reason: "x")
    Debug.decision(request, layer(exclusive: 0.1), false, 0.5)
    Debug.decision(request, layer(type: "Controller", exclusive: 3.0), false, 0.5)

    assert_empty File.read(@file.path)
  end

  def test_summary_backtrace_shows_what_the_server_will_parse
    root = ScoutApm::Agent.instance.context.environment.root
    raw = ["#{root}/app/models/user.rb:12:in 'User#save'", "#{root}/services/billing.rb:3:in 'Billing#run'"]
    kept = ["app/models/user.rb:12:in `save'"]
    Debug.summary_backtrace(layer, raw, kept)

    event = events.last
    assert_equal "summary_bt", event["event"]
    assert_equal ["save"], event["method_parsed_by_server"]
    assert_equal ["#{root}/services/billing.rb:3:in 'Billing#run'"], event["under_root_not_kept"]
  end

  def test_span_backtrace_reports_skipped_frames
    Debug.span_backtrace(layer, [{ "file" => "app/a.rb", "line" => "1", "function" => "go" }], ["weird frame"])

    event = events.last
    assert_equal ["go"], event["functions"]
    assert_equal 1, event["skipped"]
    assert_equal ["weird frame"], event["skipped_sample"]
  end

  def test_stops_per_layer_events_at_the_limit
    ENV['SCOUT_BACKTRACE_DEBUG_LIMIT'] = '2'
    Debug.reset!
    request = stub(backtrace_skip_reason: "under_threshold")
    5.times { Debug.decision(request, layer(exclusive: 0.9), false, 0.5) }

    assert_equal ["environment", "decision", "decision", "limit_reached"], events.map { |e| e["event"] }
  end
end
