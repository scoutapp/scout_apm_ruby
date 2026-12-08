module ScoutApm
  module ServerIntegrations
    class Puma
      attr_reader :logger

      def initialize(logger)
        @logger = logger
      end

      def name
        :puma
      end

      def forking?
        return false unless defined?(::Puma)
        options = ::Puma.cli_config.instance_variable_get(:@options)
        options[:preload_app]
      rescue
        false
      end

      def present?
        return false unless defined?(::Puma)
        return true if File.basename($0) =~ /\Apuma/
        # `bin/rails server` runs Puma through its Rack handler, so $0 is
        # "rails". Once Puma is running, its Launcher exists. (Not while the
        # app boots: detection is repeated before the startup report.)
        !::Puma.autoload?(:Launcher) && defined?(::Puma::Launcher) &&
          ObjectSpace.each_object(::Puma::Launcher).any?
      rescue
        false
      end

      # Puma::UserFileDefaultOptions exposes `options` based on three underlying
      # hashes: user_options, file_options, and default_options. While getting an `options`
      # key consults all three underlying hashes, setting an `options` key only sets the
      # user_options hash:
      #
      #    def [](key)
      #      fetch(key)
      #    end
      #
      #    def []=(key, value)
      #      user_options[key] = value
      #    end
      #
      #    def fetch(key, default_value = nil)
      #      return user_options[key]    if user_options.key?(key)
      #      return file_options[key]    if file_options.key?(key)
      #      return default_options[key] if default_options.key?(key)
      #
      #      default_value
      #    end
      #
      # Because of this, we can't read options[:before_worker_boot], modify, and then re-set
      # options[:before_worker_boot], since doing so could cause duplication if `before_worker_boot`
      # exists on the other two underlying hashes (file_options, default_options).
      #
      # To get around this, we explicitly read from `user_options` only, and still set using `options[]=`,
      # which Puma allows for setting `user_options`.
      #
      def install
        old = ::Puma.cli_config.options.user_options[:before_worker_boot] || []

        hook =
          if Gem::Version.new(::Puma::Const::PUMA_VERSION) < Gem::Version.new("7.0.0")
            # Puma < 7 uses a raw block
            Proc.new do
              logger.info "Installing Puma worker loop."
              ScoutApm::Agent.instance.start
            end
          else
            # Puma >= 7 uses the structured hook format:
            # https://github.com/puma/puma/commit/b16790f7a3c1bfc1847225a58897c9fbd19981f8
            {
              block: Proc.new {
                logger.info "Installing Puma worker loop."
                ScoutApm::Agent.instance.start
              },
              id: nil,
              cluster_only: false
            }
          end
        
        new = Array.new(old) + [hook]
        ::Puma.cli_config.options[:before_worker_boot] = new
      rescue
        logger.warn "Unable to install Puma worker loop: #{$!.message}"
      end

      def found?
        true
      end
    end
  end
end
