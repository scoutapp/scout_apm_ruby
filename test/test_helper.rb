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
    ScoutApm::Agent.instance.stop_background_worker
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
