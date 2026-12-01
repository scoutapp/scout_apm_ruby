require 'test_helper'

class PumaIntegrationTest < Minitest::Test
  def setup
    super
    skip "Puma is loaded" if defined?(::Puma)
    Object.const_set(:Puma, Module.new)
    @defined_puma = true
    ::Puma.const_set(:Launcher, Class.new)
    @puma = ScoutApm::ServerIntegrations::Puma.new(Logger.new(nil))
  end

  def teardown
    Object.send(:remove_const, :Puma) if @defined_puma
    super
  end

  # `bin/rails server` runs Puma through its Rack handler, so $0 is "rails".
  # (This file's name must not start with "puma": $0 does when run alone.)
  def test_present_when_a_puma_launcher_is_running
    launcher = ::Puma::Launcher.new

    assert @puma.present?
    launcher # keep it alive for ObjectSpace
  end

  def test_not_present_when_puma_is_only_loaded
    GC.start
    refute @puma.present?
  end
end
