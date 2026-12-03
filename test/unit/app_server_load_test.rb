require 'test_helper'

class AppServerLoadTest < Minitest::Test
  # Loading ActiveRecord::Base runs the app's on_load(:active_record) hooks,
  # so building the report must not be what loads it (#656). Runs in a forked
  # child, since this process may already have loaded ActiveRecord.
  def test_building_the_report_does_not_load_active_record_base
    skip "needs fork()" unless Process.respond_to?(:fork)
    base_file = File.expand_path("../tmp/fake_active_record_base.rb", __dir__)
    File.write(base_file, "module ActiveRecord; class Base; end; end\n$fake_active_record_base_loaded = true\n")

    loaded = in_child do
      Object.send(:remove_const, :ActiveRecord) if defined?(::ActiveRecord)
      Object.const_set(:ActiveRecord, Module.new)
      ::ActiveRecord.autoload(:Base, base_file)
      ScoutApm::AppServerLoad.new(ScoutApm::Agent.instance.context).data
      !!$fake_active_record_base_loaded
    end

    refute loaded, "AppServerLoad#data loaded ActiveRecord::Base"
  ensure
    File.delete(base_file) if base_file && File.exist?(base_file)
  end
end
