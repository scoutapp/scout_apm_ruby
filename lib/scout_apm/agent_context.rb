module ScoutApm
  class AgentContext

    attr_accessor :extensions

    # Initially start up without attempting to load a configuration file. We
    # need to be able to lookup configuration options like "application_root"
    # which would then in turn influence where the yaml configuration file is
    # located
    #
    # Later in initialization, we set config= to include the file.
    def initialize()
      @logger = LoggerFactory.build_minimal_logger
      @process_start_time = Time.now
      @extensions = ScoutApm::Extensions::Config.new(self)
      @fork_mutex = Mutex.new
    end

    def marshal_dump
      []
    end

    def marshal_load(*args)
      @logger = LoggerFactory.build_minimal_logger
      @process_start_time = Time.now
      @fork_mutex = Mutex.new
    end

    #####################################
    #  Lifecycle: Remote Server/Client
    #
    #  This allows short lived forked processes to communicate back to the parent process.
    #  Used in the Resque instrumentation
    #
    #  Parent Pre-fork: start_remote_server! once
    #  Child Post-fork: become_remote_client! after each fork
    #
    #  TODO: Figure out where to extract this to
    #####################################

    def start_remote_server!(bind, port)
      return if @remote_server && @remote_server.started?

      logger.info("Starting Remote Agent Server")

      # Generated before forking, so every child inherits it and the server
      # only accepts messages from its own children.
      @remote_token ||= SecureRandom.hex(32)

      # Start the listening web server only in parent process.
      begin
        @remote_server = build_remote_server(bind, port)
        @remote_server.start
      rescue Errno::EADDRINUSE
        # Another process (e.g. a second Resque parent on this host) has the
        # port. Bind a free port instead; children inherit it below.
        logger.info("Remote Agent Server: port #{port} is in use, binding a free port instead")
        @remote_server = build_remote_server(bind, 0)
        @remote_server.start
      end
    end

    # Execute this in the child process of a remote agent. The parent is
    # expected to have its accepting webserver up and running
    def become_remote_client!(host, port)
      # Use the port the parent actually bound, which differs from the
      # configured one if that was in use.
      port = @remote_server.port if @remote_server && @remote_server.port
      logger.debug("Becoming Remote Agent (reporting to: #{host}:#{port})")
      @fork_mutex.synchronize do
        # Drop what the parent collected (its buffered errors, say), as
        # check_fork! would, then report through the parent.
        reset_process_state
        @recorder = ScoutApm::Remote::Recorder.new(host, port, logger, @remote_token)
        @store = ScoutApm::FakeStore.new
        @remote_client = true
        @pid = Process.pid
      end
    end

    # True in a process that reports through a remote server (a Resque job
    # child) rather than on its own.
    def remote_client?
      @remote_client
    end

    def build_remote_server(bind, port)
      ScoutApm::Remote::Server.new(
        bind,
        port,
        ScoutApm::Remote::Router.new(ScoutApm::SynchronousRecorder.new(self), logger),
        logger,
        @remote_token
      )
    end
    private :build_remote_server


    ###############
    #  Accessors  #
    ###############

    attr_reader :process_start_time

    def config
      @config ||= ScoutApm::Config.without_file(self)
    end

    def environment
      @environment ||= ScoutApm::Environment.instance
    end

    def started?
      @started
    end

    def shutting_down?
      @shutting_down
    end

    # True once the app has finished booting (Rails' after_initialize). The
    # agent doesn't report before then. A Rails app that finished initializing
    # before the agent was installed (scout_apm required late) counts too. An
    # app that loads the rails gem without a Rails app (a Sinatra app, say)
    # has no after_initialize: it counts once it installs the agent, or
    # straight away while `Rails.application` is nil.
    def booted?
      @booted ||= rails_app_initialized?
      @booted || (!rails_managed? && (installed? || rails_without_app?))
    end

    # Agent threads start only once the app has booted, never while the
    # process shuts down, and never in a Resque job child, which reports
    # through its parent.
    def may_start_threads?
      !remote_client? && booted? && !shutting_down?
    end

    def rails_app_initialized?
      return false unless defined?(::Rails) && ::Rails.respond_to?(:application)
      app = ::Rails.application
      !!(app && app.respond_to?(:initialized?) && app.initialized?)
    rescue
      false
    end
    private :rails_app_initialized?

    # Rails is loaded but no Rails app is defined. A Rails app defines one in
    # config/application.rb, before it serves anything, and the Railtie marks
    # the agent Rails-managed before it installs it. In a Rails app this is
    # also true while its gems load, before the app class exists; nothing
    # starts then, since the agent's instruments aren't installed yet.
    def rails_without_app?
      defined?(::Rails) && ::Rails.respond_to?(:application) && ::Rails.application.nil?
    rescue
      false
    end
    private :rails_without_app?

    def installed?
      @installed
    end

    # True when the Railtie installs the agent, so booting waits for the
    # Rails app to initialize.
    def rails_managed?
      @rails_managed
    end

    def logger
      @logger ||= LoggerFactory.build(config, environment)
    end

    def sampling
      @sampling ||= ScoutApm::Sampling.new(config)
    end

    def ignored_uris
      @ignored_uris ||= ScoutApm::IgnoredUris.new(config.value('ignore'))
    end

    # Kept across a fork, so policies an app adds while it boots apply in
    # every forked worker. They read the per-process data below when called.
    def slow_request_policy
      @slow_request_policy ||= ScoutApm::SlowRequestPolicy.new(self).tap{|p| p.add_default_policies }
    end

    def slow_job_policy
      @slow_job_policy ||= ScoutApm::SlowRequestPolicy.new(self).tap{|p| p.add_default_policies }
    end

    # The getters of request data a process collects (these, +store+,
    # +recorder+ and +error_buffer+) first drop what a forked child inherited
    # (+check_fork!+).

    # Maintains a Histogram of insignificant/significant autoinstrument layers.
    # significant = 1
    # insignificant = 0
    def auto_instruments_layer_histograms
      check_fork!
      @auto_instruments_layer_histograms ||= ScoutApm::RequestHistograms.new
    end

    # Histogram of the cumulative requests since the start of the process
    def request_histograms
      check_fork!
      @request_histograms ||= ScoutApm::RequestHistograms.new
    end

    # Histogram of the requests, distinct by reporting period (minute)
    # { StoreReportingPeriodTimestamp => RequestHistograms }
    def request_histograms_by_time
      check_fork!
      @request_histograms_by_time ||= Hash.new { |h, k| h[k] = ScoutApm::RequestHistograms.new }
    end

    def transaction_time_consumed
      check_fork!
      @transaction_time_consumed ||= ScoutApm::TransactionTimeConsumed.new
    end

    # Built under the fork mutex, so concurrent first requests (in a new
    # process, or right after a fork) can't each build one and leave one
    # request's metrics in a store that is never reported.
    def store
      check_fork!
      @store || @fork_mutex.synchronize { @store || (self.store = ScoutApm::Store.new(self)) }
    end

    def layaway
      @layaway ||= ScoutApm::Layaway.new(self)
    end

    # Built under the fork mutex for the same reason as the store: an async
    # recorder that loses the race would leave its thread idling forever.
    def recorder
      check_fork!
      @recorder || @fork_mutex.synchronize { @recorder ||= RecorderFactory.build(self) }
    end

    # A forked child inherits the parent's unreported metrics, buffered
    # errors, samplers (with the parent's CPU baseline), histograms, time
    # consumed per endpoint and recorder. Drop them the first time the child
    # touches any of them, so the child reports only its own work.
    def check_fork!
      pid = Process.pid
      return if @pid == pid

      @fork_mutex.synchronize do
        return if @pid == pid

        reset_process_state if @pid
        @pid = pid
      end
    end

    # True when this process built its store, so recorded something of its
    # own, rather than still holding the one of a parent it forked from.
    def own_store?
      !!(@store && @pid == Process.pid && !remote_client?)
    end

    # The request data a process collects and reports. Callers hold
    # @fork_mutex. A Resque job child's store and recorder only forward to
    # its parent and hold nothing of their own, so a process the job forks
    # keeps them and forwards too.
    def reset_process_state
      unless remote_client?
        @store = nil
        @recorder = nil
      end
      @error_buffer = nil
      @request_histograms = nil
      @request_histograms_by_time = nil
      @auto_instruments_layer_histograms = nil
      @transaction_time_consumed = nil
    end
    private :reset_process_state

    def dev_trace_enabled?
      config.value('dev_trace') && environment.env == "development"
    end

    ###################
    #  Error Service  #
    ###################

    def error_buffer
      check_fork!
      @error_buffer || @fork_mutex.synchronize { @error_buffer ||= ScoutApm::ErrorService::ErrorBuffer.new(self) }
    end

    def ignored_exceptions
      @ignored_exceptions ||= ScoutApm::ErrorService::IgnoredExceptions.new(self, config.value('errors_ignored_exceptions'))
    end

    #############
    #  Setters  #
    #############

    # When we set the config for any reason, there are some values we must
    # reinitialize, since the config could have changed their settings, so nil
    # them out here, then let them get lazily reset as needed
    #
    # Don't use this in initializer, since it'll attempt to log immediately
    def config=(config)
      @config = config

      @logger = nil

      log_configuration_settings

      @ignored_uris = nil
      @slow_request_policy = nil
      @slow_job_policy = nil
      @request_histograms = nil
      @request_histograms_by_time = nil
      @store = nil
      @layaway = nil
      @recorder = nil
    end

    def installed!
      @installed = true
    end

    def started!
      @started = true
    end

    def rails_managed!
      @rails_managed = true
    end

    def booted!
      @booted = true
    end

    def shutting_down!
      @shutting_down = true
    end

    def store=(store)
      @pid = Process.pid
      @store = store

      # Installs the default samplers
      # Don't install samplers on nil stores
      if store
        ScoutApm::Instruments::Samplers::DEFAULT_SAMPLERS.each { |s| store.add_sampler(s) }
      end
    end

    def recorder=(recorder)
      @recorder = recorder
    end

    # I believe this is only useful for testing?
    def environment=(env)
      @environment = env
    end

    #########################
    #  Callbacks & helpers  #
    #
    #  Should find ways to remove these into external spots
    #########################

    # Called after config is reset and loaded from file
    def log_configuration_settings
      @config.log_settings(logger)

      if !@config.any_keys_found?
        logger.info("No configuration file loaded, and no configuration found in ENV. " +
                    "For assistance configuring Scout, visit " +
                    "https://docs.scoutapm.com/#ruby-configuration-options")
      end
    end
  end

  class RecorderFactory
    def self.build(context)
      if context.config.value("async_recording")
        context.logger.debug("Using asynchronous recording")
        ScoutApm::BackgroundRecorder.new(context)
      else
        context.logger.debug("Using synchronous recording")
        ScoutApm::SynchronousRecorder.new(context).start
      end
    end
  end

  class LoggerFactory
    def self.build(config, environment)
      ScoutApm::Logger.new(environment.root,
        {
          :log_level     => config.value('log_level'),
          :log_file_path => config.value('log_file_path'),
          :stdout        => config.value('log_stdout') || environment.platform_integration.log_to_stdout?,
          :stderr        => config.value('log_stderr'),
          :logger_class  => config.value('log_class'),
        }
      )
    end

    def self.build_minimal_logger
      ScoutApm::Logger.new(nil, :stdout => true, :log_level => ENV["SCOUT_LOG_LEVEL"])
    end
  end
end
