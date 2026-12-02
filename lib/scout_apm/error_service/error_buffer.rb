# Holds onto exceptions, and moves them forward to shipping when appropriate
module ScoutApm
  module ErrorService
    class ErrorBuffer
      include Enumerable

      attr_reader :agent_context

      def initialize(agent_context)
        @agent_context = agent_context
        @error_records = []
        @mutex = Monitor.new
      end

      # Drops the exception unless errors_enabled is set, or when it matches
      # errors_ignored_exceptions, so no caller can queue an error for
      # shipping that the config says to skip.
      def capture(exception, env)
        return unless agent_context.config.value("errors_enabled")
        return if agent_context.ignored_exceptions.ignored?(exception)

        context = ScoutApm::Context.current

        @mutex.synchronize {
          @error_records << ErrorRecord.new(agent_context, exception, env, context)
        }

        # The error worker only runs once there is an error to ship.
        begin
          ScoutApm::Agent.instance.ensure_error_reporting
        rescue => e
          agent_context.logger.debug("Failed to start the error service: #{e.message}")
        end
      end

      def get_and_reset_error_records
        @mutex.synchronize {
          ret = @error_records
          @error_records = []
          ret
        }
      end

      # Enables enumerable - for count and each and similar methods
      def each
        @error_records.each do |error_record|
          yield error_record
        end
      end
    end
  end
end
