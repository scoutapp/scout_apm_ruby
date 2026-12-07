# Load & Start simplecov before loading scout_apm
require 'simplecov'
SimpleCov.start

require 'minitest/autorun'
require 'minitest/mock'
require 'minitest/pride'
require 'mocha/minitest'
require 'pry'


require 'active_support/core_ext/string/inflections'

require 'scout_apm'

Kernel.module_eval do
  # Unset a constant without private access.
  def self.const_unset(const)
    self.instance_eval { remove_const(const) }
  end

  def silence_warnings(&block)
    warn_level = $VERBOSE
    $VERBOSE = nil
    result = block.call
    $VERBOSE = warn_level
    result
  end

  # Returns any deprecation warnings (eg. mutating a string literal on Ruby 3.4+) emitted by the block.
  def capture_deprecation_warnings(&block)
    return "" unless Warning.respond_to?(:[]=)
    deprecated = Warning[:deprecated]
    Warning[:deprecated] = true
    _out, err = capture_io(&block)
    err
  ensure
    Warning[:deprecated] = deprecated if Warning.respond_to?(:[]=)
  end
end

# A test helper class to create a temporary "configuration" we can control entirely purposes
class FakeConfigOverlay
  def initialize(values)
    @values = values
  end

  def value(key)
    @values[key]
  end
  
  def value_present?(key)
    val = value(key)
    val.respond_to?(:empty?) ? !val.empty? : false
  end

  def values
    @values
  end

  def has_key?(key)
    @values.has_key?(key)
  end

  def name
    "agent-test-config-overlay"
  end

  def any_keys_found?
    true
  end
end

class FakeEnvironment
  def initialize(values)
    @values = values
  end

  def method_missing(sym)
    if @values.has_key?(sym)
      @values[sym]
    else
      raise "#{sym} not found in FakeEnvironment"
    end
  end
end

def remove_rails_namespace
  Object.send(:remove_const, "Rails") if defined?(Rails)
end

def fake_rails(version)
  remove_rails_namespace if (ENV["SCOUT_TEST_FEATURES"] || "").include?("instruments")

  Kernel.const_set("Rails", Module.new {
    # ActionView 8.1+ StructuredEventSubscriber calls Rails.try(:root)
    def self.root; nil; end
  })
  Kernel.const_set("ActionController", Module.new)
  r = Kernel.const_get("Rails")
  r.const_set("VERSION", Module.new)
  v = r.const_get("VERSION")
  v.const_set("MAJOR", version)

  assert_equal version, Rails::VERSION::MAJOR
end

def clean_fake_rails
  Kernel.send(:remove_const, "Rails") if defined?(Kernel::Rails)
  Kernel.send(:remove_const, "ActionController") if defined?(Kernel::ActionController)
end

# Points Rails.application at +app+, defining a bare Rails when it isn't loaded.
def with_rails_application(app)
  if defined?(::Rails)
    ::Rails.stubs(:application).returns(app)
    yield
  else
    Object.const_set(:Rails, Module.new)
    ::Rails.define_singleton_method(:application) { app }
    begin
      yield
    ensure
      Object.send(:remove_const, :Rails)
    end
  end
end

def fake_sinatra
  Kernel.const_set("Sinatra", Module.new)
  s = Kernel.const_get("Sinatra")
  s.const_set("Base", Module.new)
end

def clean_fake_sinatra
  Kernel.const_unset("Sinatra") if defined?(Kernel::Sinatra)
end

# Helpers available to all tests
class Minitest::Test
  def setup
    Thread.current[:scout_request] = nil
    reopen_logger
    FileUtils.mkdir_p(DATA_FILE_DIR)
    ENV['SCOUT_DATA_FILE'] = DATA_FILE_PATH
  end

  def teardown
    # Only a started worker: stopping also saves a store recorded without
    # one, and tests may have mocked the singleton's context.
    agent = ScoutApm::Agent.instance
    agent.stop_background_worker if agent.instance_variable_get(:@background_worker)
    File.delete(DATA_FILE_PATH) if File.exist?(DATA_FILE_PATH)
  end

  def set_rack_env(env)
    ENV['RACK_ENV'] = "production"
    ScoutApm::Environment.instance.instance_variable_set("@env", nil)
  end

  def reopen_logger
    @log_contents = StringIO.new
    @logger = Logger.new(@log_contents)
    ScoutApm::Agent.instance.instance_variable_set("@logger", @logger)
  end

  def make_fake_environment(values)
    FakeEnvironment.new(values)
  end

  # XXX: Make it easy to override context here?
  def make_fake_config(values)
    ScoutApm::Config.new(agent_context, [FakeConfigOverlay.new(values), ScoutApm::Config::ConfigNull.new] )
  end

  def make_fake_context(values)
    ScoutApm::AgentContext.new.tap { |c| c.config = make_fake_config(values) }
  end

  def agent_context
    ScoutApm::Agent.instance.context
  end

  # Runs the block in a forked child and returns its result, which must
  # survive Marshal. The child leaves with exit!, which skips the test
  # process's at_exit hooks (Minitest). An exception in the child fails the
  # test, as does a child that hasn't finished within +timeout+ seconds
  # (it is killed), so a hang fails the test instead of the suite.
  def in_child(timeout = 10)
    reader, writer = IO.pipe
    pid = Process.fork do
      begin
        reader.close
        result = [:ok, yield]
      rescue Exception => e
        result = [:error, "#{e.class}: #{e.message}\n#{Array(e.backtrace).first(5).join("\n")}"]
      ensure
        writer.write(Marshal.dump(result))
        writer.close
        exit!(0)
      end
    end
    writer.close
    unless IO.select([reader], nil, nil, timeout)
      Process.kill(:KILL, pid)
      Process.wait(pid)
      reader.close
      flunk("The forked child didn't finish within #{timeout}s")
    end
    status, value = Marshal.load(reader.read)
    reader.close
    Process.wait(pid)
    flunk("The forked child raised #{value}") if status == :error
    value
  end

  DATA_FILE_DIR = File.dirname(__FILE__) + '/tmp'
  DATA_FILE_PATH = "#{DATA_FILE_DIR}/scout_apm.db"
end

class FakeRecorder
  attr_reader :requests

  def initialize
    @requests = []
  end

  def start
    # nothing to do
    self
  end

  def stop
    # nothing to do
  end

  def record!(request)
    @requests << request
  end
end

module CustomAsserts
  def assert_false(thing)
    assert !thing
  end
end

class Minitest::Test
  include CustomAsserts
end

class FakeTrackedRequest
  def self.new_web_request(uri)
    context = ScoutApm::Agent.instance.context
    fake_store = ScoutApm::FakeStore.new
    req = ScoutApm::TrackedRequest.new(context, fake_store)

    first_layer = ScoutApm::Layer.new("Controller", "index")
    req.start_layer(first_layer)
    req.annotate_request(:uri => uri)

    req
  end

  def self.new_job_request(job_name)
    context = ScoutApm::Agent.instance.context
    fake_store = ScoutApm::FakeStore.new
    req = ScoutApm::TrackedRequest.new(context, fake_store)

    first_layer = ScoutApm::Layer.new("Job", job_name)
    req.start_layer(first_layer)

    req
  end
end

# Throwaway (non-singleton) agents for lifecycle tests. Include in a test
# class; teardown stops any threads the agents started.
module TestAgents
  def setup
    super
    @test_agents = []
    # No at_exit handlers, startup reports or periodic reporting from tests.
    ScoutApm::Agent::ExitHandler.any_instance.stubs(:install)
    ScoutApm::AppServerLoad.any_instance.stubs(:send_now)
    ScoutApm::PeriodicWork.any_instance.stubs(:run)
    ScoutApm::ErrorService::PeriodicWork.any_instance.stubs(:run)
  end

  def teardown
    @test_agents.each { |agent| stop_test_agent(agent) }
    # The base teardown stops the singleton's worker, not these agents'.
    ScoutApm::Agent.unstub(:instance)
    super
  end

  # Installed and booted, but not started, so arm doesn't reload the config
  # from a file. Pass started = false to have arm install instruments.
  def build_agent(overrides = {}, started = true)
    agent = ScoutApm::Agent.new
    overlays = [
      FakeConfigOverlay.new({ 'monitor' => true }.merge(overrides)),
      ScoutApm::Config::ConfigDefaults.new,
      ScoutApm::Config::ConfigNull.new,
    ]
    agent.context.config = ScoutApm::Config.new(agent.context, overlays)
    agent.context.installed!
    agent.context.booted!
    agent.context.started! if started
    @test_agents << agent
    agent
  end

  def stop_test_agent(agent)
    %w(background_worker error_service_background_worker).each do |name|
      worker = agent.instance_variable_get("@#{name}")
      thread = agent.instance_variable_get("@#{name}_thread")
      worker.stop if worker
      thread.join(2) if thread && thread.alive?
    end
    recorder = agent.context.instance_variable_get(:@recorder)
    recorder.stop if recorder.is_a?(ScoutApm::BackgroundRecorder)
  end

  def agent_threads(agent)
    threads = [
      agent.instance_variable_get(:@background_worker_thread),
      agent.instance_variable_get(:@error_service_background_worker_thread),
    ]
    recorder = agent.context.instance_variable_get(:@recorder)
    threads << recorder.thread if recorder.is_a?(ScoutApm::BackgroundRecorder)
    threads.compact.select(&:alive?)
  end

  # Records a request through the agent's recorder, as an instrumented
  # controller action (or job, with type "Job") would.
  def record_request(agent, type = "Controller", name = "users/index")
    ScoutApm::Agent.stubs(:instance).returns(agent)
    req = ScoutApm::RequestManager.lookup
    req.start_layer(ScoutApm::Layer.new(type, name))
    req.stop_layer
    req
  end

  def wait_until(timeout = 2)
    deadline = Time.now + timeout
    sleep 0.01 until yield || Time.now > deadline
  end

  def metric_names(store)
    store.instance_variable_get(:@reporting_periods).values.flat_map { |rp|
      rp.metric_set.metrics.keys.map(&:metric_name)
    }
  end
end
