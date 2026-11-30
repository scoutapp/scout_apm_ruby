require 'test_helper'

require 'scout_apm/config'
require 'tmpdir'
require 'logger'
require 'stringio'

class ConfigTest < Minitest::Test
  def setup
    @context = ScoutApm::AgentContext.new
  end

  def test_initalize_without_a_config
    conf = ScoutApm::Config.without_file(@context)

    # nil for random keys
    assert_nil conf.value('log_file_path')

    # but has values for defaulted keys
    assert conf.value('host')

    # and still reads from ENV
    ENV['SCOUT_CONFIG_TEST_KEY'] = 'testval'
    assert_equal 'testval', conf.value('config_test_key')
  end

  def test_ssl_cert_file_defaults_to_os_store_when_cert_file_exists
    Dir.mktmpdir do |dir|
      cert_file = File.join(dir, 'cert.pem')
      File.write(cert_file, 'certificate')

      assert_nil ScoutApm::Config::ConfigDefaults.default_ssl_cert_file(cert_file, File.join(dir, 'missing'), {})
    end
  end

  def test_ssl_cert_file_defaults_to_os_store_when_only_cert_dir_has_hashed_certs
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, '5ad8a5d6.0'), 'certificate')

      assert_nil ScoutApm::Config::ConfigDefaults.default_ssl_cert_file(File.join(dir, 'missing'), dir, {})
    end
  end

  def test_ssl_cert_file_falls_back_to_bundled_file_when_cert_dir_is_empty
    Dir.mktmpdir do |dir|
      defaults = ScoutApm::Config::ConfigDefaults
      assert_equal defaults::BUNDLED_SSL_CERT_FILE,
                   defaults.default_ssl_cert_file(File.join(dir, 'missing'), dir, {})
    end
  end

  def test_ssl_cert_file_falls_back_to_bundled_file_when_cert_dir_has_no_hashed_certs
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'README'), 'not a certificate')

      defaults = ScoutApm::Config::ConfigDefaults
      assert_equal defaults::BUNDLED_SSL_CERT_FILE,
                   defaults.default_ssl_cert_file(File.join(dir, 'missing'), dir, {})
    end
  end

  def test_ssl_cert_file_ignores_cert_dir_names_invalid_in_the_locale_encoding
    # An existing directory that needs no cleanup: Dir.mktmpdir's cleanup calls
    # Dir.entries too, which the stub would intercept.
    dir = File.dirname(__FILE__)
    invalid_name = "\xFFcert".dup.force_encoding('UTF-8')
    Dir.stubs(:entries).with(dir).returns(['.', '..', invalid_name, '5ad8a5d6.0'])

    assert_nil ScoutApm::Config::ConfigDefaults.default_ssl_cert_file(File.join(dir, 'missing'), dir, {})
  end

  def test_bundled_ssl_cert_file_loads_into_a_cert_store
    bundled = ScoutApm::Config::ConfigDefaults::BUNDLED_SSL_CERT_FILE
    OpenSSL::X509::Store.new.add_file(bundled)

    assert_operator File.binread(bundled).scan('-----BEGIN CERTIFICATE-----').size, :>, 100
  end

  def test_ssl_cert_file_falls_back_to_bundled_file_without_os_store
    Dir.mktmpdir do |dir|
      defaults = ScoutApm::Config::ConfigDefaults
      assert_equal defaults::BUNDLED_SSL_CERT_FILE,
                   defaults.default_ssl_cert_file(File.join(dir, 'missing.pem'), File.join(dir, 'missing-certs'), {})
    end
  end

  def test_ssl_cert_file_keeps_bundled_file_when_ssl_cert_file_env_is_set
    Dir.mktmpdir do |dir|
      cert_file = File.join(dir, 'cert.pem')
      File.write(cert_file, 'certificate')

      defaults = ScoutApm::Config::ConfigDefaults
      assert_equal defaults::BUNDLED_SSL_CERT_FILE,
                   defaults.default_ssl_cert_file(cert_file, dir, 'SSL_CERT_FILE' => '/etc/internal-ca.pem')
    end
  end

  def test_ssl_cert_file_keeps_bundled_file_when_ssl_cert_dir_env_is_set
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, '5ad8a5d6.0'), 'certificate')

      defaults = ScoutApm::Config::ConfigDefaults
      assert_equal defaults::BUNDLED_SSL_CERT_FILE,
                   defaults.default_ssl_cert_file(File.join(dir, 'missing'), dir, 'SSL_CERT_DIR' => '/etc/internal-certs')
    end
  end

  def test_ssl_trust_store_message_for_os_store
    conf = make_fake_config('ssl_cert_file' => nil)
    assert_match(/OpenSSL's default trust store/, conf.ssl_trust_store_message)
  end

  def test_ssl_trust_store_message_for_bundled_file
    conf = make_fake_config('ssl_cert_file' => ScoutApm::Config::ConfigDefaults::BUNDLED_SSL_CERT_FILE)
    assert_match(/bundled CA file/, conf.ssl_trust_store_message)
  end

  def test_ssl_trust_store_message_for_explicit_file
    conf = make_fake_config('ssl_cert_file' => '/tmp/custom-ca.pem')
    assert_equal 'HTTPS reporting verifies against ssl_cert_file /tmp/custom-ca.pem', conf.ssl_trust_store_message
  end

  def test_explicit_ssl_cert_file_overrides_default
    ENV['SCOUT_SSL_CERT_FILE'] = '/tmp/custom-ca.pem'
    assert_equal '/tmp/custom-ca.pem', ScoutApm::Config.without_file(@context).value('ssl_cert_file')
  ensure
    ENV.delete('SCOUT_SSL_CERT_FILE')
  end

  def test_loading_a_file
    set_rack_env('production')

    conf_file = File.expand_path('../../data/config_test_1.yml', __FILE__)
    conf = ScoutApm::Config.with_file(@context, conf_file)

    assert_equal 'debug', conf.value('log_level')
    assert_equal 'APM Test Conf (Production)', conf.value('name')
  end

  def test_loading_file_without_env_in_file
    conf_file = File.expand_path("../../data/config_test_1.yml", __FILE__)
    conf = ScoutApm::Config.with_file(@context, conf_file, :environment => "staging")

    assert_equal "info", conf.value('log_level') # the default value
    assert_nil nil, conf.value('name')         # the default value
  end

  def test_boolean_coercion
    coercion = ScoutApm::Config::BooleanCoercion.new
    assert_equal true, coercion.coerce("true")
    assert_equal true, coercion.coerce("t")
    assert_equal false, coercion.coerce("false")
    assert_equal false, coercion.coerce("f")
    assert_equal false, coercion.coerce("")

    assert_equal true, coercion.coerce(true)
    assert_equal false, coercion.coerce(false)
    assert_equal false, coercion.coerce(nil)

    assert_equal true, coercion.coerce(1)
    assert_equal true, coercion.coerce(20)
    assert_equal true, coercion.coerce(-1)
    assert_equal false, coercion.coerce(0)

    # for any other unknown class, there is no clear answer, so be safe and say false.
    assert_equal false, coercion.coerce([])
  end

  def test_json_coersion
    coercion = ScoutApm::Config::JsonCoercion.new
    assert_equal [1,2,3], coercion.coerce('[1,2,3]')
    assert_equal ['foo/bar','baz/quux'], coercion.coerce('["foo/bar", "baz/quux"]')

    assert_equal({"foo" => "bar"}, coercion.coerce('{"foo": "bar"}'))

    assert_equal true, coercion.coerce(true)
    assert_equal 10, coercion.coerce(10)
    assert_equal ["a"], coercion.coerce(["a"])
  end

  def test_integer_coercion
    coercion = ScoutApm::Config::IntegerCoercion.new
    assert_equal 1, coercion.coerce("1")
    assert_equal 1, coercion.coerce(1)
    assert_equal 0, coercion.coerce("0")
    assert_equal 0, coercion.coerce(0)
    assert_equal 0, coercion.coerce("")
    assert_equal 0, coercion.coerce(nil)
  end

  def test_nullable_integer_coercion
    coercion = ScoutApm::Config::NullableIntegerCoercion.new
    assert_equal 1, coercion.coerce("1")
    assert_equal 1, coercion.coerce(1)
    assert_equal 0, coercion.coerce("0")
    assert_equal 0, coercion.coerce(0)
    assert_equal 0, coercion.coerce("")
    assert_nil coercion.coerce(nil)
  end

  def test_sample_rate_coercion
    coercion = ScoutApm::Config::SampleRateCoercion.new
    # Preserves nil and empty strings
    assert_nil coercion.coerce(nil)
    assert_nil coercion.coerce("")
    assert_nil coercion.coerce("  ")
    # Float strings work
    assert_in_delta 1.0, coercion.coerce("1")
    assert_in_delta 0.015, coercion.coerce("1.5")
    assert_in_delta 0.5, coercion.coerce("0.5")
    assert_in_delta 0.01, coercion.coerce("0.01")
    # Numbers work
    assert_in_delta 1.0, coercion.coerce(1)
    assert_in_delta 0.015, coercion.coerce(1.5)
    assert_in_delta 0.0, coercion.coerce("0")
    assert_in_delta 0.0, coercion.coerce(0)
    # Backwards compatibility: values > 1 treated as percentages
    assert_in_delta 0.15, coercion.coerce("15")
    assert_in_delta 0.15, coercion.coerce(15)
    # Clamping
    assert_in_delta 0, coercion.coerce("-2.5")
  end

  def test_timeout_coercion_accepts_positive_numbers
    coercion = ScoutApm::Config::TimeoutCoercion.new('read_timeout')
    # Integers and Floats, as YAML gives them
    assert_equal 2, coercion.coerce(2)
    assert_in_delta 2.5, coercion.coerce(2.5)
    assert_in_delta 0.25, coercion.coerce(0.25)
    # Numeric strings, as ENV gives them
    assert_in_delta 2.0, coercion.coerce("2")
    assert_in_delta 2.5, coercion.coerce("2.5")
    assert_in_delta 3.0, coercion.coerce(" 3 ")
  end

  def test_timeout_coercion_falls_back_to_default_for_invalid_values
    coercion = ScoutApm::Config::TimeoutCoercion.new('read_timeout')
    default = ScoutApm::Config::ConfigDefaults::DEFAULTS.fetch('read_timeout')

    ["abc", "5s", "", "  ", "0", "-1", "-2.5", 0, 0.0, -1, -2.5,
     Float::INFINITY, Float::NAN, nil, true, false, [5], {}].each do |val|
      assert_equal default, coercion.coerce(val), "expected #{val.inspect} to fall back to the default"
    end
  end

  def test_timeout_coercion_uses_each_keys_own_default
    defaults = ScoutApm::Config::ConfigDefaults::DEFAULTS
    %w[connect_timeout read_timeout write_timeout].each do |key|
      assert_equal defaults.fetch(key), ScoutApm::Config::TimeoutCoercion.new(key).coerce("abc")
    end
  end

  def test_timeout_settings_use_timeout_coercion
    %w[connect_timeout read_timeout write_timeout].each do |key|
      assert_kind_of ScoutApm::Config::TimeoutCoercion, ScoutApm::Config::SETTING_COERCIONS.fetch(key)
      assert_equal 5, ScoutApm::Config::ConfigDefaults::DEFAULTS.fetch(key)
    end
  end

  def test_invalid_timeout_from_env_falls_back_to_default
    ENV['SCOUT_READ_TIMEOUT'] = 'abc'
    ENV['SCOUT_CONNECT_TIMEOUT'] = '2.5'
    conf = ScoutApm::Config.without_file(@context)
    assert_equal 5, conf.value('read_timeout')
    assert_in_delta 2.5, conf.value('connect_timeout')
  ensure
    ENV.delete('SCOUT_READ_TIMEOUT')
    ENV.delete('SCOUT_CONNECT_TIMEOUT')
  end

  def test_rejected_timeout_messages_name_rejected_values_only
    ENV['SCOUT_READ_TIMEOUT'] = '5s'
    ENV['SCOUT_CONNECT_TIMEOUT'] = '2'
    conf = ScoutApm::Config.without_file(@context)

    messages = conf.rejected_timeout_messages
    assert_equal 1, messages.length
    assert_equal 'Ignoring read_timeout "5s" from environment: expected a positive number of seconds. Using the default of 5.',
                 messages.first
  ensure
    ENV.delete('SCOUT_READ_TIMEOUT')
    ENV.delete('SCOUT_CONNECT_TIMEOUT')
  end

  def test_rejected_timeout_messages_empty_for_defaults
    assert_equal [], ScoutApm::Config.without_file(@context).rejected_timeout_messages
    assert_equal [], make_fake_config({}).rejected_timeout_messages
  end

  def test_log_settings_warns_about_rejected_timeouts
    ENV['SCOUT_WRITE_TIMEOUT'] = '-1'
    conf = ScoutApm::Config.without_file(@context)
    io = StringIO.new
    conf.log_settings(::Logger.new(io))

    assert_match(/WARN -- : Ignoring write_timeout "-1" from environment/, io.string)
  ensure
    ENV.delete('SCOUT_WRITE_TIMEOUT')
  end

  def test_any_keys_found
    ENV.stubs(:has_key?).returns(nil)

    conf = ScoutApm::Config.with_file(@context, "a_file_that_doesnt_exist.yml")
    assert ! conf.any_keys_found?

    ENV.stubs(:has_key?).with("SCOUT_MONITOR").returns("true")
    conf = ScoutApm::Config.with_file(@context, "a_file_that_doesnt_exist.yml")
    assert conf.any_keys_found?
  end

  def test_endpoint_sample_rate_from_env_with_float_string
    ENV['SCOUT_ENDPOINT_SAMPLE_RATE'] = '0.01'
    conf = ScoutApm::Config.without_file(@context)
    assert_in_delta 0.01, conf.value('endpoint_sample_rate')
  ensure
    ENV.delete('SCOUT_ENDPOINT_SAMPLE_RATE')
  end

  def test_job_sample_rate_from_env_with_float_string
    ENV['SCOUT_JOB_SAMPLE_RATE'] = '0.01'
    conf = ScoutApm::Config.without_file(@context)
    assert_in_delta 0.01, conf.value('job_sample_rate')
  ensure
    ENV.delete('SCOUT_JOB_SAMPLE_RATE')
  end

  def test_endpoint_sample_rate_backwards_compat_with_percentage
    # Values > 1 should be treated as percentages for backwards compatibility
    ENV['SCOUT_ENDPOINT_SAMPLE_RATE'] = '15'
    conf = ScoutApm::Config.without_file(@context)
    assert_in_delta 0.15, conf.value('endpoint_sample_rate')
  ensure
    ENV.delete('SCOUT_ENDPOINT_SAMPLE_RATE')
  end

  def test_job_sample_rate_backwards_compat_with_percentage
    # Values > 1 should be treated as percentages for backwards compatibility
    ENV['SCOUT_JOB_SAMPLE_RATE'] = '15'
    conf = ScoutApm::Config.without_file(@context)
    assert_in_delta 0.15, conf.value('job_sample_rate')
  ensure
    ENV.delete('SCOUT_JOB_SAMPLE_RATE')
  end

  def test_endpoint_sample_rate_nil_when_not_set
    # Nil allows sampling to fall through to global sample_rate
    ENV.delete('SCOUT_ENDPOINT_SAMPLE_RATE')
    conf = ScoutApm::Config.without_file(@context)
    assert_nil conf.value('endpoint_sample_rate')
  end

  def test_job_sample_rate_nil_when_not_set
    # Nil allows sampling to fall through to global sample_rate
    ENV.delete('SCOUT_JOB_SAMPLE_RATE')
    conf = ScoutApm::Config.without_file(@context)
    assert_nil conf.value('job_sample_rate')
  end
end
