module ScoutApm
  # The entry-point for the ScoutApm Agent.
  #
  # Only one Agent instance is created per-Ruby process, and it coordinates the lifecycle of the monitoring.
  #   - initializes various data stores
  #   - coordinates configuration & logging
  #   - starts background threads, running periodically
  #   - installs shutdown hooks
  class Agent
    # see self.instance
    @@instance = nil

    attr_reader :context

    attr_accessor :options # options passed to the agent when +#start+ is called.

    attr_reader :instrument_manager

    # All access to the agent is thru this class method to ensure multiple Agent instances are not initialized per-Ruby process.
    def self.instance(options = {})
      @@instance ||= self.new(options)
    end

    # First call of the agent. Does very little so that the object can be created, and exist.
    def initialize(options = {})
      @options = options
      @context = ScoutApm::AgentContext.new
      @reporting_mutex = Mutex.new
      @thread_retry_at = {}
    end

    def logger
      context.logger
    end

    # Loads the config, installs instruments and integrations, and arms the
    # agent if its preconditions pass. Starts no threads and makes no network
    # calls. Each process starts reporting on its first work, through
    # +ensure_reporting+.
    def install(force=false)
      context.config = ScoutApm::Config.with_file(context, context.config.value("config_file"))

      logger.info "Scout Agent [#{ScoutApm::VERSION}] Initialized"

      if should_load_instruments? || force
        instrument_manager.install!
        install_background_job_integrations
        install_app_server_integration
      else
        logger.info "Not Loading Instruments"
      end

      logger.info "Scout Agent [#{ScoutApm::VERSION}] Installed"

      context.installed!
      install_exit_handler

      @preconditions = ScoutApm::Agent::Preconditions.new
      if @preconditions.check?(context) || force
        arm
      end
    end

    # Readies the agent to record: instruments installed, started. Creates no
    # threads and makes no network calls, so it is safe in a process that will
    # fork (a preloading app server's master). Reporting starts later, per
    # process, through +ensure_reporting+.
    #
    # The monitor precondition is checked explicitly, and we will *never* start with monitor = false
    def arm
      return unless context.config.value('monitor')

      install unless context.installed?
      return if context.started?

      instrument_manager.install! if should_load_instruments?

      context.started!
    end

    # Starts reporting from this process now. Called from app server and job
    # framework hooks that run in the process doing the work.
    def start(_opts={})
      arm
      ensure_reporting
    end

    # Waits this long before trying again to create a thread that failed.
    THREAD_RETRY_DELAY = 60

    # Starts the metrics worker in this process unless it is already running.
    # Called when a request or job starts and when one is recorded (by
    # TrackedRequest), by the middleware, and by +start+. A process that never
    # does any work (a preloading master) never reports, and a forked child
    # starts its own worker on its first work.
    def ensure_reporting
      return true if reporting? && background_worker_running?
      # Checked before taking the mutex too, so requests don't queue on it
      # while reporting can't start.
      return false unless context.config.value('monitor') && may_start_threads?(METRICS_WORKER)

      @reporting_mutex.synchronize do
        return true if reporting? && background_worker_running?
        return false unless may_start_threads?(METRICS_WORKER)

        arm
        return false unless context.started?
        context.check_fork!

        return false unless background_worker_running? || start_metrics_worker

        @reporting_pid = Process.pid
        true
      end
    end

    # Starts the error service worker once an error is captured.
    def ensure_error_reporting
      return true if error_service_background_worker_running?
      return false unless context.config.value('monitor')

      @reporting_mutex.synchronize do
        return true if error_service_background_worker_running?
        may_start_threads?(ERROR_WORKER) && start_error_service_background_worker
      end
    end

    # True in the process whose metrics worker this agent started.
    def reporting?
      @reporting_pid == Process.pid
    end

    METRICS_WORKER = "background worker".freeze
    ERROR_WORKER = "error service".freeze

    # See AgentContext#may_start_threads?. Also, a worker whose thread just
    # failed to start in this process isn't retried straight away.
    def may_start_threads?(worker)
      return false unless context.may_start_threads?
      pid, retry_at = @thread_retry_at[worker]
      !(pid == Process.pid && Time.now < retry_at)
    end
    private :may_start_threads?

    def instrument_manager
      @instrument_manager ||= ScoutApm::InstrumentManager.new(context)
    end

    def log_environment
      bg_names = context.environment.background_job_integrations.map{|bg| bg.name }.join(", ")

      logger.info(
        "Scout Agent [#{ScoutApm::VERSION}] starting for [#{context.environment.application_name}] " +
        "Framework [#{context.environment.framework}] " +
        "App Server [#{context.environment.app_server}] " +
        "Background Job Framework [#{bg_names}] " +
        "Hostname [#{context.environment.hostname}]"
      )
    end

    # Attempts to install all background job integrations. This can come up if
    # an app has both Resque and Sidekiq - we want both to be installed if
    # possible, it's no harm to have the "wrong" one also installed while running.
    def install_background_job_integrations
      context.environment.background_job_integrations.each do |int|
        int.install
        logger.info "Installed Background Job Integration [#{int.name}]"
      end
    end

    # Installs the app server's hooks, so a worker process can start reporting
    # before its first request (such as Puma's +before_worker_boot+). Nothing
    # starts at install.
    def install_app_server_integration
      context.environment.app_server_integration.install
      logger.info "Installed Application Server Integration [#{context.environment.app_server}]."
    end

    # If true, the agent will start regardless of safety checks.
    def force?
      @options[:force]
    end

    # monitor is the key configuration here. If it is true, then we want the
    # instruments. If it is false, we mostly don't want them, unless you're
    # asking for devtrace (ie. not reporting to apm servers as a real app, but
    # only for local browsers).
    def should_load_instruments?
      return true if context.config.value('dev_trace')
      context.config.value('monitor')
    end

    #################################
    #  Background Worker Lifecycle  #
    #################################

    # Kept for apps that call it from their own app server hooks (such as
    # Puma's on_worker_boot), as older integrations did. Starts reporting from
    # this process, the same way the first request would. The arguments are ignored.
    # => true if this process is reporting
    def start_background_worker(_quiet=false, _startup_report=false)
      ensure_reporting
    end

    # Kept for compatibility with apps that call it; the agent no longer uses
    # it. Each process starts reporting lazily, so calling
    # +start_background_worker+ is always safe.
    def start_background_worker?
      true
    end

    # Creates the worker thread. The worker thread is a loop that runs continuously. It sleeps for +Agent#period+ and when it wakes,
    # processes data, either saving it to disk or reporting to Scout.
    # => true if thread & worker got started
    # => false if it wasn't started (either due to already running, or other preconditions)
    def start_metrics_worker
      return false if !context.config.value('monitor') || background_worker_running? || context.shutting_down?

      logger.info "Initializing worker thread."

      periodic_work = ScoutApm::PeriodicWork.new(context)

      # Sent once per process tree: not by a process that already sent it,
      # nor by a child forked from one (a Resque job's child, say). The
      # workers of a preloading master that never reported each send one.
      startup_report = !@startup_report_started

      worker = @background_worker = ScoutApm::BackgroundWorker.new(context)
      @background_worker_thread = Thread.new do
        # Sent from this thread rather than one of its own, so it is one fewer
        # thread. Stopping doesn't wait for it.
        if startup_report
          Thread.current.thread_variable_set(SENDING_STARTUP_REPORT, true)
          begin
            send_startup_report
          ensure
            Thread.current.thread_variable_set(SENDING_STARTUP_REPORT, false)
          end
        end
        # This thread's own worker, so a thread that outlived a stop never
        # runs a replacement worker's loop, nor its own once stopped.
        if worker.running?
          worker.start {
            periodic_work.run
            # Errors captured when the error worker's thread couldn't be
            # created wait in the buffer until it starts.
            ensure_error_reporting if context.error_buffer.any?
          }
        end
      end
      @startup_report_started = true

      return true
    rescue ThreadError => e
      thread_failed(METRICS_WORKER, e)
    end

    private :start_metrics_worker

    # Set on the metrics thread while it sends the startup report.
    SENDING_STARTUP_REPORT = :scout_apm_sending_startup_report

    # Sends the startup report (AppServerLoad). Runs once the app has booted
    # and is doing work, so the app server can be detected again: under
    # `bin/rails server` Puma can't be detected while the app boots.
    def send_startup_report
      # Not worth holding up the exit for.
      return if context.shutting_down?

      context.environment.app_server_integration(true)
      log_environment
      AppServerLoad.new(context).send_now
    rescue => e
      logger.info("Failed Sending Application Startup Info - #{e.message}")
      logger.debug(e.backtrace.join("\t\n"))
    end
    private :send_startup_report

    # Registered at install, before the app's own at_exit hooks, so it runs
    # after them (Ruby runs them in reverse) and saves what they record. It
    # does nothing in a process that isn't reporting. Registered once per
    # process tree: a forked child inherits it.
    def install_exit_handler
      return if @exit_handler_installed || !context.config.value('monitor')
      ScoutApm::Agent::ExitHandler.new(context).install
      @exit_handler_installed = true
    end
    private :install_exit_handler

    # True when this process couldn't create its metrics thread, so it
    # records inline and has no worker to save what it records.
    def metrics_thread_failed?
      pid, _retry_at = @thread_retry_at[METRICS_WORKER]
      pid == Process.pid
    end

    # Kept per worker and per process, so neither another worker nor a
    # forked child waits out this failure.
    def thread_failed(worker, error)
      @thread_retry_at[worker] = [Process.pid, Time.now + THREAD_RETRY_DELAY]
      message = "Couldn't start the Scout #{worker} thread, will retry in #{THREAD_RETRY_DELAY}s: #{error.message}"
      # Warned once per process; a forked child warns about its own.
      @thread_failure_logged_pid == Process.pid ? logger.debug(message) : logger.warn(message)
      @thread_failure_logged_pid = Process.pid
      false
    end
    private :thread_failed

    # Stops reporting for good. Marked under the reporting mutex, so a
    # request inside +ensure_reporting+ either finishes starting its worker
    # before this stops it, or sees the shutdown and starts none.
    def shutdown
      @reporting_mutex.synchronize { context.shutting_down! }
      stop_background_worker
    end

    # Added to the reporting timeouts in +stop_timeout+.
    STOP_TIMEOUT_MARGIN = 1

    # How long stopping waits for the worker thread to finish what it is
    # doing: long enough for a typical report to Scout to finish or time out.
    # The timeouts apply to each connect and socket call, so a report that
    # trickles in, or posts to several hosts, can take longer; it is then cut
    # off and gives up its claim on the minute, so another process can send
    # it. The metrics are saved before.
    def stop_timeout
      %w(connect_timeout write_timeout read_timeout).
        map { |name| context.config.value(name) }.inject(:+) + STOP_TIMEOUT_MARGIN
    end

    # Also saves what a process recorded without a worker (inline, when the
    # worker's thread couldn't be created).
    def stop_background_worker
      return unless @background_worker || context.own_store?

      logger.info("Stopping background worker")
      @background_worker.stop if @background_worker
      context.store.write_to_layaway(context.layaway, :force)
      # The thread is nil when it couldn't be created. Stopping the worker
      # wakes it only if it is waiting for its next run; it isn't woken here
      # (Thread#wakeup), which would cancel a report's DNS lookup on Ruby 3.3.
      # Not waited for while it sends the startup report: a short-lived
      # process (a one-off job) would wait out the timeouts at exit whenever
      # Scout is slow or unreachable.
      thread = @background_worker_thread
      if thread && thread.alive? && thread != Thread.current &&
          !thread.thread_variable_get(SENDING_STARTUP_REPORT)
        thread.join(stop_timeout)
      end
    end

    def background_worker_running?
      @background_worker_thread          &&
        @background_worker_thread.alive? &&
        @background_worker               &&
        @background_worker.running?
    end

    # seconds to batch error reports
    ERROR_SEND_FREQUENCY = 5
    def start_error_service_background_worker
      periodic_work = ScoutApm::ErrorService::PeriodicWork.new(context)

      @error_service_background_worker = ScoutApm::BackgroundWorker.new(context, ERROR_SEND_FREQUENCY)
      @error_service_background_worker_thread = Thread.new do
        @error_service_background_worker.start {
          periodic_work.run
        }
      end
      true
    rescue ThreadError => e
      thread_failed(ERROR_WORKER, e)
    end

    def error_service_background_worker_running?
      @error_service_background_worker_thread          &&
        @error_service_background_worker_thread.alive? &&
        @error_service_background_worker               &&
        @error_service_background_worker.running?
    end
  end
end
