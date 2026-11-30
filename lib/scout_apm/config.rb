require 'yaml'
require 'erb'
require 'openssl'

require 'scout_apm/environment'

# Valid Config Options:
#
# This list is complete, but some are old and unused, or for developers of
# scout_apm itself. See the documentation at https://docs.scoutapm.com for
# customer-focused documentation.
#
# application_root - override the detected directory of the application
# collect_remote_ip - automatically capture user's IP into a Trace's Context
# compress_payload - true/false to enable gzipping of payload
# connect_timeout  - seconds to wait when opening a connection to the reporting host before giving up. A positive number; invalid values use the default. Default: 5
# data_file        - override the default temporary storage location. Must be a location in a writable directory
# dev_trace        - true or false. Enables always-on tracing in development environmen only
# direct_host      - override the default "direct" host. The direct_host bypasses the ingestion pipeline and goes directly to the webserver, and is primarily used for features under development.
# enable_background_jobs - true or false
# host             - configuration used in development
# hostname         - override the default hostname detection. Default varies by environment - either system hostname, or PAAS hostname
# key              - the account key with Scout APM. Found in Settings in the Web UI
# log_file_path    - either a directory or "STDOUT".
# log_level        - DEBUG / INFO / WARN as usual
# max_traces       - Internal: An experiment in trace quality, this requires a server-side setting as well. Setting this to a higher value will make your app server work harder for no benefit.
# monitor          - true or false.  False prevents any instrumentation from starting
# name             - override the name reported to APM. This is the name that shows in the Web UI
# profile          - turn on/off scoutprof (only applicable in Gem versions including scoutprof)
# proxy            - an http proxy
# read_timeout     - seconds to wait for a response from the reporting host before giving up. A positive number; invalid values use the default. Default: 5
# report_format    - 'json' or 'marshal'. Marshal is legacy and will be removed.
# scm_subdirectory - if the app root lives in source management in a subdirectory. E.g. #{SCM_ROOT}/src
# uri_reporting    - 'path' or 'full_path' default is 'full_path', which reports URL params as well as the path.
# write_timeout    - seconds to wait while sending a payload to the reporting host before giving up (Ruby 2.6+). A positive number; invalid values use the default. Default: 5
# job_params_capture - true/false to enable capturing of job args in the context.
# job_filtered_params - An array of job argument names to filter/redact out of job reports.
# record_queue_time - true/false to enable recording of queuetime.
# remote_agent_host - Internal: What host to bind to, and also send messages to for remote. Default: 127.0.0.1.
# remote_agent_port - What port to bind the remote webserver to
# start_resque_server_instrument - Used in special situations with certain Resque installs
# timeline_traces - true/false to enable sending of of the timeline trace format.
# auto_instruments - true/false whether to install autoinstruments. Only installed if on a supported Ruby version.
# auto_instruments_ignore  - An array of file names to exclude from autoinstruments (Ex: ['application_controller']).
# use_prepend              - Whether to apply instrumentation using Module#Prepend instead
#                            of Module#alias_method (Default: false)
# alias_method_instruments - If `use_prepend` is true, continue to use Module#alias_method for
#                            any instruments listed in this array. Default: []
# prepend_instruments      - If `use_prepend` is false, force using Module#prepend for any
#                            instruments listed in this array. Default: []
# ignore_endpoints         - An array of endpoints to ignore. These are matched as regular expressions. (supercedes 'ignore')
# ignore_jobs              - An array of job names to ignore.
# sample_rate              - Rate to sample entire application. A float between 0 and 1. 0 means no requests are tracked, 1 means all are, .05 means 5% are.
# sample_endpoints         - An array of endpoints to sample. These are matched as regular expressions with individual sample rate of 0 to 1.
# sample_jobs              - An array of job names with individual sample rate of 0 to 1.
# endpoint_sample_rate     - Rate to sample all endpoints. A float between 0 and 1. 0 means no requests are tracked, 1 means all. (supercedes 'sample_rate')
# job_sample_rate          - Rate to sample all jobs. A float between 0 and 1. 0 means no requests are tracked, 1 means all. (supercedes 'sample_rate')
#
#
# Errors Service Configuration
# errors_enabled - true/false to enable the errors service
# errors_ignored_exceptions - An array of exception classes to ignore.
# errors_filtered_params - An array of parameter names to filter/redact out of error reports.
# errors_env_capture - An array of environment variables to capture in error reports.
# errors_host - The host to send error reports to.
#
# Any of these config settings can be set with an environment variable prefixed
# by SCOUT_ and uppercasing the key: SCOUT_LOG_LEVEL for instance.

module ScoutApm
  class Config
    KNOWN_CONFIG_OPTIONS = [
        'application_root',
        'async_recording',
        'collect_remote_ip',
        'compress_payload',
        'config_file',
        'connect_timeout',
        'data_file',
        'database_metric_limit',
        'database_metric_report_limit',
        'detailed_middleware',
        'dev_trace',
        'direct_host',
        'disabled_instruments',
        'enable_background_jobs',
        'external_service_metric_limit',
        'external_service_metric_report_limit',
        'host',
        'hostname',
        'ignore',
        'ignore_endpoints',
        'ignore_jobs',
        'key',
        'log_class',
        'log_file_path',
        'log_level',
        'log_stderr',
        'log_stdout',
        'max_traces',
        'monitor',
        'name',
        'profile',
        'proxy',
        'read_timeout',
        'record_queue_time',
        'job_params_capture',
        'job_filtered_params',
        'remote_agent_host',
        'remote_agent_port',
        'report_format',
        'revision_sha',
        'sample_rate',
        'sample_endpoints',
        'sample_jobs',
        'endpoint_sample_rate',
        'job_sample_rate',
        'scm_subdirectory',
        'start_resque_server_instrument',
        'ssl_cert_file',
        'uri_reporting',
        'write_timeout',
        'instrument_http_url_length',
        'timeline_traces',
        'auto_instruments',
        'auto_instruments_ignore',
        'use_prepend',
        'alias_method_instruments',
        'prepend_instruments',
        'backtrace_additional_directories',

        # Error Service Related Configuration
        'errors_enabled',
        'errors_ignored_exceptions',
        'errors_filtered_params',
        'errors_env_capture',
        'errors_host',
    ]

    ################################################################################
    # Coersions
    #
    # Since we get values from environment variables, which are always strings,
    # we need to be able to coerce them into the correct data type.  For
    # instance, setting "SCOUT_ENABLE=false" should be interpreted as being the
    # boolean false, not a string that is present & true.
    #
    # Similarly, this will help parsing YAML configurations if the user has a
    # key like:
    #   monitor: "false"
    ################################################################################

    # Any boolean is passed through
    # A string is false iff it is 0 length, is "f", or "false" - otherwise true
    # An number is false if it is exactly 0
    # Other types are false
    class BooleanCoercion
      def coerce(val)
        case val
        when NilClass
          false
        when TrueClass
          val
        when FalseClass
          val
        when String
          coerce_string(val)
        when Numeric
          val != 0
        else
          false
        end
      end

      def coerce_string(val)
        val = val.downcase.strip
        return false if val.length == 0
        return false if val == "f"
        return false if val == "false"

        true
      end
    end

    # If the passed value is a string, attempt to decode as json
    # This is a no-op unless the `JSON` constant is defined
    class JsonCoercion
      def coerce(val)
        case val
        when String
          if defined?(JSON) && JSON.respond_to?(:parse)
            JSON.parse(val)
          else
            val
          end
        else
          val
        end
      end
    end

    class IntegerCoercion
      def coerce(val)
        val.to_i
      end
    end

    class NullableIntegerCoercion
      def coerce(val)
        return val if val.nil?
        val.to_i
      end
    end

    # Simply returns the passed in value, without change
    class NullCoercion
      def coerce(val)
        val
      end
    end

    class SampleRateCoercion
      def coerce(val)
        return nil if val.nil?
        return nil if val.to_s.strip.empty?
        v = val.to_f
        # Anything above 1 is assumed a percentage for backwards compat, so convert to a decimal
        if v > 1
          v = v / 100
        end
        if v < 0 || v > 1
          v = v.clamp(0, 1)
        end
        v
      end
    end

    # Seconds for a reporting HTTP timeout. Accepts a positive, finite Integer
    # or Float, or a String (e.g. "2", "2.5" from ENV) parsed with
    # Kernel#Float, so strings like "5s" are rejected rather than truncated.
    # Anything unusable, such as "abc", "5s", "", 0, negatives, nil or
    # booleans, falls back to the key's entry in ConfigDefaults::DEFAULTS.
    class TimeoutCoercion
      def initialize(key)
        @key = key
      end

      def coerce(val)
        parse(val) || default
      end

      # The value as seconds, or nil when it isn't a usable timeout.
      def parse(val)
        seconds = case val
                  when Integer, Float
                    val
                  when String
                    begin
                      Float(val.strip)
                    rescue ArgumentError
                      nil
                    end
                  end
        seconds if seconds && seconds.finite? && seconds > 0
      end

      # Looked up at call time: ConfigDefaults is defined below SETTING_COERCIONS.
      def default
        ConfigDefaults::DEFAULTS.fetch(@key)
      end
    end

    # Map of config keys to coercions.  Any key not listed here will be passed
    # through without modification.


    SETTING_COERCIONS = {
      'async_recording' => BooleanCoercion.new,
      'detailed_middleware' => BooleanCoercion.new,
      'dev_trace' => BooleanCoercion.new,
      'enable_background_jobs' => BooleanCoercion.new,
      'ignore' => JsonCoercion.new,
      'ignore_endpoints' => JsonCoercion.new,
      'ignore_jobs' => JsonCoercion.new,
      'max_traces' => IntegerCoercion.new,
      'monitor' => BooleanCoercion.new,
      'collect_remote_ip' => BooleanCoercion.new,
      'compress_payload' => BooleanCoercion.new,
      'connect_timeout' => TimeoutCoercion.new('connect_timeout'),
      'read_timeout' => TimeoutCoercion.new('read_timeout'),
      'write_timeout' => TimeoutCoercion.new('write_timeout'),
      'database_metric_limit'  => IntegerCoercion.new,
      'database_metric_report_limit' => IntegerCoercion.new,
      'external_service_metric_limit'  => IntegerCoercion.new,
      'external_service_metric_report_limit' => IntegerCoercion.new,
      'instrument_http_url_length' => IntegerCoercion.new,
      'record_queue_time' => BooleanCoercion.new,
      'job_params_capture' => BooleanCoercion.new,
      'job_filtered_params' => JsonCoercion.new,
      'sample_rate' => SampleRateCoercion.new,
      'sample_endpoints' => JsonCoercion.new,
      'sample_jobs' => JsonCoercion.new,
      'endpoint_sample_rate' => SampleRateCoercion.new,
      'job_sample_rate' => SampleRateCoercion.new,
      'start_resque_server_instrument' => BooleanCoercion.new,
      'timeline_traces' => BooleanCoercion.new,
      'auto_instruments' => BooleanCoercion.new,
      'auto_instruments_ignore' => JsonCoercion.new,
      'use_prepend' => BooleanCoercion.new,
      'alias_method_instruments' => JsonCoercion.new,
      'prepend_instruments' => JsonCoercion.new,
      'errors_enabled' => BooleanCoercion.new,
      'errors_ignored_exceptions' => JsonCoercion.new,
      'errors_filtered_params' => JsonCoercion.new,
      'errors_env_capture' => JsonCoercion.new,
      'backtrace_additional_directories' => JsonCoercion.new,
    }


    ################################################################################
    # Configuration layers & reading
    ################################################################################

    # Load up a config instance without attempting to load a file.
    # Useful for bootstrapping.
    def self.without_file(context)
      overlays = [
        ConfigEnvironment.new,
        ConfigDefaults.new,
        ConfigNull.new,
      ]
      new(context, overlays)
    end

    # Load up a config instance, attempting to load a yaml file.  Allows a
    # definite location if requested, or will attempt to load the default
    # configuration file: APP_ROOT/config/scout_apm.yml
    def self.with_file(context, file_path=nil, config={})
      overlays = [
        ConfigEnvironment.new,
        ConfigFile.new(context, file_path, config),
        ConfigDefaults.new,
        ConfigNull.new,
      ]
      new(context, overlays)
    end

    def initialize(context, overlays)
      @context = context
      @overlays = Array(overlays)
    end

    # For a given key, what is the first overlay says that it can handle it?
    def overlay_for_key(key)
      @overlays.detect{ |overlay| overlay.has_key?(key) }
    end

    def value(key)
      if ! KNOWN_CONFIG_OPTIONS.include?(key)
        logger.debug("Requested looking up a unknown configuration key: #{key} (not a problem. Evaluate and add to config.rb)")
      end

      o = overlay_for_key(key)
      raw_value = if o
                    o.value(key)
                  else
                    # No overlay said it could handle this key, bail out with nil.
                    nil
                  end

      coercion = SETTING_COERCIONS.fetch(key, NullCoercion.new)
      coercion.coerce(raw_value)
    end

    # https://github.com/rails/rails/blob/aca037411eab504a48c41472e696547da1543a19/activesupport/lib/active_support/core_ext/object/blank.rb#L25
    def value_present?(key)
      val = value(key)
      val.respond_to?(:empty?) ? !val.empty? : false
    end

    # Did we load anything for configuration?
    def any_keys_found?
      @overlays.any? { |overlay| overlay.any_keys_found? }
    end

    # Returns an array of config keys, values, and source
    # {key: "monitor", value: "true", source: "environment"}
    #
    def all_settings
      KNOWN_CONFIG_OPTIONS.inject([]) do |memo, key|
        o = overlay_for_key(key)
        memo << {:key => key, :value => value(key).inspect, :source => o.name}
      end
    end

    def log_settings(logger)
      logger.debug(
        "Resolved Setting Values:\n" +
        all_settings.map{|hsh| "#{hsh[:source]} - #{hsh[:key]}: #{hsh[:value]}"}.join("\n")
      )
      logger.debug(ssl_trust_store_message)
      rejected_timeout_messages.each { |message| logger.warn(message) }
    end

    # A message for each timeout setting whose supplied value was rejected in
    # favour of the default, so a typo like SCOUT_READ_TIMEOUT=5s is visible.
    def rejected_timeout_messages
      SETTING_COERCIONS.each_with_object([]) do |(key, coercion), messages|
        next unless coercion.is_a?(TimeoutCoercion)

        overlay = overlay_for_key(key)
        next if overlay.nil? || overlay.is_a?(ConfigDefaults) || overlay.is_a?(ConfigNull)

        raw_value = overlay.value(key)
        next if coercion.parse(raw_value)

        messages << "Ignoring #{key} #{raw_value.inspect} from #{overlay.name}: " \
                    "expected a positive number of seconds. Using the default of #{coercion.default}."
      end
    end

    def ssl_trust_store_message
      cert_file = value('ssl_cert_file')
      if cert_file.nil?
        "HTTPS reporting verifies against OpenSSL's default trust store " \
          "(#{OpenSSL::X509::DEFAULT_CERT_FILE}, #{OpenSSL::X509::DEFAULT_CERT_DIR})"
      elsif cert_file == ConfigDefaults::BUNDLED_SSL_CERT_FILE
        "HTTPS reporting verifies against the bundled CA file #{cert_file}"
      else
        "HTTPS reporting verifies against ssl_cert_file #{cert_file}"
      end
    end

    def logger
      @context.logger
    end

    class ConfigDefaults
      # Mozilla's CA bundle as published by curl (https://curl.se/docs/caextract.html).
      # To refresh it, download https://curl.se/ca/cacert.pem, check it against
      # https://curl.se/ca/cacert.pem.sha256, and replace data/cacert.pem unmodified.
      BUNDLED_SSL_CERT_FILE = File.join(File.dirname(__FILE__), *%w[.. .. data cacert.pem])

      def self.default_ssl_cert_file(cert_file=OpenSSL::X509::DEFAULT_CERT_FILE,
                                     cert_dir=OpenSSL::X509::DEFAULT_CERT_DIR,
                                     env=ENV)
        # SSL_CERT_FILE and SSL_CERT_DIR replace OpenSSL's default store, often
        # with a bundle meant only for internal services. The bundled file has
        # always taken precedence over them, so keep it when either is set.
        # SCOUT_SSL_CERT_FILE still selects any other file explicitly.
        return BUNDLED_SSL_CERT_FILE if env.key?(OpenSSL::X509::DEFAULT_CERT_FILE_ENV) ||
                                        env.key?(OpenSSL::X509::DEFAULT_CERT_DIR_ENV)

        # nil leaves Net::HTTP on OpenSSL's default trust store.
        return nil if (File.file?(cert_file) && File.readable?(cert_file)) ||
                      hashed_cert_dir?(cert_dir)

        BUNDLED_SSL_CERT_FILE
      end

      # OpenSSL only finds CAs in a directory through hash links such as
      # "5ad8a5d6.0". A directory without any, like the empty /etc/ssl/certs
      # left by installing openssl without ca-certificates, has nothing to trust.
      # Names are matched as binary because this runs at require time, and a
      # name that is invalid in the locale's encoding would raise ArgumentError.
      def self.hashed_cert_dir?(cert_dir)
        File.directory?(cert_dir) &&
          Dir.entries(cert_dir).any? { |name| name.b =~ /\A\h{8}\.\d+\z/n }
      rescue SystemCallError
        false
      end

      DEFAULTS = {
        'compress_payload'                     => true,
        'connect_timeout'                      => 5,    # seconds; Net::HTTP open_timeout for reporting
        'detailed_middleware'                  => false,
        'dev_trace'                            => false,
        'direct_host'                          => 'https://apm.scoutapp.com',
        'disabled_instruments'                 => [],
        'enable_background_jobs'               => true,
        'host'                                 => 'https://checkin.scoutapp.com',
        'ignore'                               => [],
        'ignore_endpoints'                     => [],
        'ignore_jobs'                          => [],
        'log_level'                            => 'info',
        'max_traces'                           => 10,
        'profile'                              => true, # for scoutprof
        'read_timeout'                         => 5,    # seconds; Net::HTTP read_timeout for reporting
        'report_format'                        => 'json',
        'scm_subdirectory'                     => '',
        'uri_reporting'                        => 'full_path',
        'write_timeout'                        => 5,    # seconds; Net::HTTP write_timeout for reporting (Ruby 2.6+)
        'remote_agent_host'                    => '127.0.0.1',
        'remote_agent_port'                    => 7721, # picked at random
        'database_metric_limit'                => 5000, # The hard limit on db metrics
        'database_metric_report_limit'         => 1000,
        'external_service_metric_limit'        => 5000, # The hard limit on external service metrics
        'external_service_metric_report_limit' => 1000,
        'instrument_http_url_length'           => 300,
        'sample_rate'                          => 1,
        'sample_endpoints'                     => [],
        'sample_jobs'                          => [],
        'endpoint_sample_rate'                 => nil,
        'job_sample_rate'                      => nil,
        'start_resque_server_instrument'       => true, # still only starts if Resque is detected
        'collect_remote_ip'                    => true,
        'job_params_capture'                   => false,
        'job_filtered_params'                  => [],
        'record_queue_time'                    => true,
        'timeline_traces'                      => true,
        'auto_instruments'                     => false,
        'auto_instruments_ignore'              => [],
        'use_prepend'                          => false,
        'alias_method_instruments'             => [],
        'prepend_instruments'                  => [],
        'ssl_cert_file'                        => default_ssl_cert_file,
        'errors_enabled'                       => false,
        'errors_ignored_exceptions'            => %w(ActiveRecord::RecordNotFound ActionController::RoutingError),
        'errors_filtered_params'               => %w(password s3-key),
        'errors_env_capture'                   => %w(),
        'errors_host'                          => 'https://errors.scoutapm.com',
        'backtrace_additional_directories'     => [],
      }.freeze

      def value(key)
        DEFAULTS[key]
      end

      def has_key?(key)
        DEFAULTS.has_key?(key)
      end

      # Defaults are here, but not counted as user specified.
      def any_keys_found?
        false
      end

      def name
        "defaults"
      end
    end


    # Good News: It has every config value you could want
    # Bad News: The content of that config value is always nil
    # Used for the null-object pattern
    class ConfigNull
      def value(*)
        nil
      end

      def has_key?(*)
        true
      end

      def any_keys_found?
        false
      end

      def name
        "no-config"
      end
    end

    class ConfigEnvironment
      def value(key)
        val = ENV[key_to_env_key(key)]
        val.to_s.strip.length.zero? ? nil : val
      end

      def has_key?(key)
        ENV.has_key?(key_to_env_key(key))
      end

      def key_to_env_key(key)
        'SCOUT_' + key.upcase
      end

      def any_keys_found?
        KNOWN_CONFIG_OPTIONS.any? { |option|
          ENV.has_key?(key_to_env_key(option))
        }
      end

      def name
        "environment"
      end
    end

    # Attempts to load a configuration file, and parse it as YAML. If the file
    # is not found, inaccessbile, or unparsable, log a message to that effect,
    # and move on.
    class ConfigFile
      def initialize(context, file_path=nil, config={})
        @context = context
        @config = config || {}
        @resolved_file_path = file_path || determine_file_path
        load_file(@resolved_file_path)
      end

      def value(key)
        if @file_loaded
          val = @settings[key]
          val.to_s.strip.length.zero? ? nil : val
        else
          nil
        end
      end

      def has_key?(key)
        @settings.has_key?(key)
      end

      def any_keys_found?
        KNOWN_CONFIG_OPTIONS.any? { |option|
          @settings.has_key?(option)
        }
      end

      def name
        "config-file"
      end

      private

      attr_reader :context

      def load_file(file)
        @settings = {}
        if !File.exist?(@resolved_file_path)
          logger.debug("Configuration file #{file} does not exist, skipping.")
          @file_loaded = false
          return
        end

        if !app_environment
          logger.debug("Could not determine application environment, aborting configuration file load")
          @file_loaded = false
          return
        end

        begin
          raw_file = File.read(@resolved_file_path)
          erb_file = ERB.new(raw_file).result(binding)
          parsed_yaml = YAML.respond_to?(:unsafe_load) ? YAML.unsafe_load(erb_file) : YAML.load(erb_file)
          file_settings = parsed_yaml[app_environment]

          if file_settings.is_a? Hash
            logger.debug("Loaded Configuration: #{@resolved_file_path}. Using environment: #{app_environment}")
            @settings = file_settings
            @file_loaded = true
          else
            logger.info("Couldn't find configuration in #{@resolved_file_path} for environment: #{app_environment}. Configuration in ENV will still be applied.")
            @file_loaded = false
          end
        rescue ScoutApm::AllExceptionsExceptOnesWeMustNotRescue => e # Everything except the most important exceptions we should never interfere with
          logger.info("Failed loading configuration file (#{@resolved_file_path}): ScoutAPM will continue starting with configuration from ENV and defaults. Exception was #{e.class}: #{e.message}#{e.backtrace.map { |bt| "\n  #{bt}" }.join('')}")
          @file_loaded = false
        end
      end

      def determine_file_path
        File.join(context.environment.root, "config", "scout_apm.yml")
      end

      def app_environment
        @config[:environment] || context.environment.env
      end

      def logger
        context.logger
      end
    end
  end
end
