require 'test_helper'
require 'scout_apm/slow_transaction'
require 'scout_apm/metric_meta'
require 'scout_apm/metric_stats'
require 'scout_apm/context'
require 'scout_apm/store'

require 'fileutils'
require 'tmpdir'
class LayawayTest < Minitest::Test
  def test_directory_uses_DATA_FILE_option
    FileUtils.mkdir_p '/tmp/scout_apm_test/data_file_option'
    config = make_fake_config("data_file" => "/tmp/scout_apm_test/data_file_option")
    context = ScoutApm::AgentContext.new().tap{|c| c.config = config }
    layaway = ScoutApm::Layaway.new(context)

    assert_equal Pathname.new("/tmp/scout_apm_test/data_file_option"), layaway.directory
  end

  def test_directory_looks_for_root_slash_tmp
    FileUtils.mkdir_p '/tmp/scout_apm_test/tmp'
    config = make_fake_config({})
    env = make_fake_environment(:root => "/tmp/scout_apm_test")
    context = ScoutApm::AgentContext.new().tap{|c| c.config = config; c.environment = env }

    assert_equal Pathname.new("/tmp/scout_apm_test/tmp"), ScoutApm::Layaway.new(context).directory
  end

  def test_layaway_file_limit_prevents_new_writes
    FileUtils.mkdir_p '/tmp/scout_apm_test/layaway_limit'
    config = make_fake_config("data_file" => "/tmp/scout_apm_test/layaway_limit")
    context = ScoutApm::AgentContext.new().tap{|c| c.config = config }
    layaway = ScoutApm::Layaway.new(context)
    layaway.delete_files_for(:all)

    context = ScoutApm::AgentContext.new
    current_time = Time.now.utc
    current_rp = ScoutApm::StoreReportingPeriod.new(current_time, context)
    stale_rp = ScoutApm::StoreReportingPeriod.new(current_time - current_time.sec - 120, context)

    # layaway.write_reporting_period returns nil on successful write
    # It should probably be changed to return true or the number of bytes written
    assert_nil layaway.write_reporting_period(stale_rp, 1)

    # layaway.write_reporting_period returns an explicit false class on failure
    assert layaway.write_reporting_period(current_rp, 1).is_a?(FalseClass)

    layaway.delete_files_for(:all)
  end

  def test_layaway_stale_regex_pattern
    data_dir = '/tmp/scout_apm_test/shared/scout_apm'
    FileUtils.mkdir_p data_dir
    # Clean out files
    FileUtils.safe_unlink(Dir.glob("#{data_dir}/scout_*_*.data"))

    config = make_fake_config({'data_file' => data_dir})
    env = make_fake_environment(:root => '/tmp/scout_apm_test')
    context = ScoutApm::AgentContext.new().tap{|c| c.config = config; c.environment = env }
    layaway = ScoutApm::Layaway.new(context)


    not_stale_time = Time.now
    not_stale_time_formatted = not_stale_time.strftime(ScoutApm::Layaway::TIME_FORMAT)

    stale_time = not_stale_time - (ScoutApm::Layaway::STALE_AGE + 120) # ScoutApm::Layaway::STALE_AGE is in seconds. Add another 2 minutes to STALE_AGE
    stale_time_formatted = stale_time.strftime(ScoutApm::Layaway::TIME_FORMAT)

    not_stale_file_names = [File.join(data_dir, "scout_#{not_stale_time_formatted}_1.data"),
                            File.join(data_dir, "scout_#{not_stale_time_formatted}_20.data")]
    stale_file_names = [File.join(data_dir, "scout_#{stale_time_formatted}_1.data"),
                        File.join(data_dir, "scout_#{stale_time_formatted}_20.data")]
    all_file_names = not_stale_file_names + stale_file_names

    (all_file_names).each do |filename|
      File.new(filename, 'w').close
    end

    assert_equal Pathname.new("/tmp/scout_apm_test/shared/scout_apm"), ScoutApm::Layaway.new(context).directory
    assert_equal all_file_names.sort, Dir.glob("#{data_dir}/*data").sort

    layaway.delete_stale_files(not_stale_time - ScoutApm::Layaway::STALE_AGE)
    assert_equal not_stale_file_names.sort, Dir.glob("#{data_dir}/*data").sort
  end

  # The process exited while its thread was posting the report, which
  # kills the thread.
  def test_an_interrupted_report_releases_its_claim_and_keeps_the_data
    with_claimable_minute do |layaway, timestamp, data_files, coordinator|
      reporting = Queue.new
      thread = Thread.new { layaway.with_claim(timestamp) { reporting << true; sleep } }
      reporting.pop
      assert File.exist?(coordinator)

      thread.kill.join

      refute File.exist?(coordinator), "the claim should be released"
      assert_equal data_files, data_files.select { |f| File.exist?(f) }
      assert layaway.with_claim(timestamp) { }, "another process can claim it"
    end
  end

  # Scout may already have the payload: another process sending the minute
  # again would count it twice.
  def test_a_report_cut_off_after_it_was_sent_keeps_its_claim
    with_claimable_minute do |layaway, timestamp, data_files, coordinator|
      reporting = Queue.new
      thread = Thread.new { layaway.with_claim(timestamp) { |_rps, claim| claim.sent!; reporting << true; sleep } }
      reporting.pop

      thread.kill.join

      assert File.exist?(coordinator), "the claim should be kept"
      refute layaway.with_claim(timestamp) { }
    end
  end

  def test_a_report_that_raises_releases_its_claim
    with_claimable_minute do |layaway, timestamp, data_files, coordinator|
      assert_raises(RuntimeError) { layaway.with_claim(timestamp) { raise "boom" } }

      refute File.exist?(coordinator)
      assert_equal data_files, data_files.select { |f| File.exist?(f) }
    end
  end

  def test_a_finished_report_deletes_its_files
    with_claimable_minute do |layaway, timestamp, data_files, coordinator|
      assert layaway.with_claim(timestamp) { }

      refute File.exist?(coordinator)
      assert_empty data_files.select { |f| File.exist?(f) }
    end
  end

  private

  def with_claimable_minute
    Dir.mktmpdir do |dir|
      context = ScoutApm::AgentContext.new.tap { |c| c.config = make_fake_config("data_file" => dir) }
      layaway = ScoutApm::Layaway.new(context)
      timestamp = ScoutApm::StoreReportingPeriodTimestamp.minutes_ago(2)
      layaway.write_reporting_period(ScoutApm::StoreReportingPeriod.new(timestamp, context))
      data_files = Dir[File.join(dir, "scout_*.data")]
      assert_equal 1, data_files.size
      coordinator = layaway.send(:glob_pattern, timestamp, :coordinator).to_s

      yield layaway, timestamp, data_files, coordinator
    end
  end
end
