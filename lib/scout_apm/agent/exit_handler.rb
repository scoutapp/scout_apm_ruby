module ScoutApm
  class Agent
    class ExitHandler
      attr_reader :context

      def initialize(context)
        @context = context
      end

      def install
        logger.debug "Shutdown handler not supported" and return unless exit_handler_supported?
        logger.debug "Installing Shutdown Handler"

        at_exit { on_exit }
      end

      private

      def on_exit
        # Registered at install, so every process inherits it, but only one
        # that reports has anything to save, or one that recorded inline
        # because its worker's thread couldn't be created. A preloading master
        # that recorded while booting (database calls in an initializer) has
        # its own store, but doesn't report.
        agent = ::ScoutApm::Agent.instance
        return unless agent.reporting? || (agent.metrics_thread_failed? && context.own_store?)

        logger.info "Shutting down Scout Agent"
        # MRI 1.9 bug drops exit codes.
        # http://bugs.ruby-lang.org/issues/5218
        if environment.ruby_19?
          status = $!.status if $!.is_a?(SystemExit)
          shutdown
          exit status if status
        else
          shutdown
        end
      end

      # Called via the at_exit handler, it:
      # (1) Stops the background worker
      # (2) Stores metrics locally (forcing current-minute metrics to be written)
      # It does not attempt to actually report metrics.
      def shutdown
        logger.info "Shutting down ScoutApm"
        ::ScoutApm::Agent.instance.shutdown
      end

      def exit_handler_supported?
        if environment.sinatra?
          logger.debug "Exit handler not supported for Sinatra"
          false
        elsif environment.jruby?
          logger.debug "Exit handler not supported for JRuby"
          false
        elsif environment.rubinius?
          logger.debug "Exit handler not supported for Rubinius"
          false
        else
          true
        end
      end

      def logger
        context.logger
      end

      def environment
        context.environment
      end
    end
  end
end
