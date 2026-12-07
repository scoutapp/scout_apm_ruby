require 'test_helper'
require 'scout_apm/background_job_integrations/resque'

class ResqueIntegrationTest < Minitest::Test
  include TestAgents

  # Stands in for Resque, keeping the before_first_fork hook to run it.
  module FakeResque
    def self.before_first_fork(&block)
      @hook = block
    end

    def self.hook
      @hook
    end
  end

  def setup
    super
    skip "Resque is loaded" if defined?(::Resque) && !::Resque.equal?(FakeResque)
    Object.const_set(:Resque, FakeResque) unless defined?(::Resque)
  end

  def teardown
    Object.send(:remove_const, :Resque) if defined?(::Resque) && ::Resque.equal?(FakeResque)
    super
  end

  # Job children that report on their own save to layaway at exit; the
  # parent sends what they save.
  def test_the_parent_reports_without_the_remote_server
    agent = build_agent('start_resque_server_instrument' => false)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.expects(:start)
    agent.context.expects(:start_remote_server!).never

    run_before_first_fork
  end

  def test_the_parent_reports_and_runs_the_remote_server
    agent = build_agent('start_resque_server_instrument' => true)
    ScoutApm::Agent.stubs(:instance).returns(agent)
    agent.expects(:start)
    agent.context.expects(:start_remote_server!)

    run_before_first_fork
  end

  private

  def run_before_first_fork
    ScoutApm::BackgroundJobIntegrations::Resque.new.install_before_first_fork
    ::Resque.hook.call
  end
end
