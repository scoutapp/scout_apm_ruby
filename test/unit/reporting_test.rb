require 'test_helper'
require 'tmpdir'

class ReportingTest < Minitest::Test
  class InspectCountingHash < Hash
    attr_reader :pretty_inspect_calls

    def pretty_inspect
      @pretty_inspect_calls = (@pretty_inspect_calls || 0) + 1
      super
    end
  end

  FakeContext = Struct.new(:logger)

  def test_log_deliver_skips_debug_dump_when_debug_is_disabled
    metrics = InspectCountingHash.new
    reporting = ScoutApm::Reporting.new(FakeContext.new(logger_at(::Logger::INFO)))

    reporting.log_deliver(metrics, [], { :agent_time => Time.now.iso8601 }, [], [])

    assert_nil metrics.pretty_inspect_calls
  end

  def test_log_deliver_writes_debug_dump_when_debug_is_enabled
    metrics = InspectCountingHash.new
    output = StringIO.new
    reporting = ScoutApm::Reporting.new(FakeContext.new(logger_at(::Logger::DEBUG, output)))

    reporting.log_deliver(metrics, [], { :agent_time => Time.now.iso8601 }, [], [])

    assert_equal 1, metrics.pretty_inspect_calls
    assert_match(/Metrics:/, output.string)
  end

  # The process exits while this thread reports, which kills the thread.
  def test_a_report_cut_off_while_connecting_releases_its_claim
    with_report_cut_off(false) do |coordinator|
      refute File.exist?(coordinator)
    end
  end

  def test_a_report_cut_off_once_its_payload_started_going_out_keeps_its_claim
    with_report_cut_off(true) do |coordinator|
      assert File.exist?(coordinator)
    end
  end

  private

  def with_report_cut_off(sending)
    Dir.mktmpdir do |dir|
      context = ScoutApm::AgentContext.new
      context.config = ScoutApm::Config.new(context, [
        FakeConfigOverlay.new('data_file' => dir),
        ScoutApm::Config::ConfigDefaults.new,
        ScoutApm::Config::ConfigNull.new,
      ])
      timestamp = ScoutApm::StoreReportingPeriodTimestamp.minutes_ago(2)
      context.layaway.write_reporting_period(ScoutApm::StoreReportingPeriod.new(timestamp, context))
      reporting = ScoutApm::Reporting.new(context)
      posting = Queue.new
      reporting.reporter.define_singleton_method(:report) do |*_args, &on_sending|
        on_sending.call if sending
        posting << true
        sleep
      end

      thread = Thread.new { reporting.report_to_server }
      posting.pop
      thread.kill.join

      yield context.layaway.send(:glob_pattern, timestamp, :coordinator).to_s
    end
  end

  def logger_at(level, output = StringIO.new)
    ::Logger.new(output).tap { |logger| logger.level = level }
  end
end
