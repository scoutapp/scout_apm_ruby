# Used to run a given task every 60 seconds.
module ScoutApm
  class BackgroundWorker
    # in seconds, time between when the worker thread wakes up and runs.
    DEFAULT_PERIOD = 60

    attr_reader :period

    attr_reader :context

    def initialize(context, period=DEFAULT_PERIOD)
      @context = context
      @period = period
      @keep_running = true
      @mutex = Mutex.new
      @stopped = ConditionVariable.new
    end

    def logger
      context.logger
    end

    def running?
      @keep_running
    end

    # Wakes the worker if it is waiting for its next run. A run in progress
    # finishes first: interrupting the thread (Thread#wakeup) would cancel a
    # DNS lookup in a report to Scout on Ruby 3.3.
    def stop
      logger.debug "Background Worker: stop requested"
      @mutex.synchronize do
        @keep_running = false
        @stopped.signal
      end
    end

    # Runs the task passed to +start+ once.
    def run_once
      @task.call if @task
    end

    # Starts running the passed block every 60 seconds (starting now).
    def start(&block)
      @task = block

      logger.debug "Background Worker: starting to run every #{period} seconds"

      # The first run should be 1 period of time from now
      next_time = Time.now + period

      loop do
        begin
          now = wait_until(next_time)

          # Bail out if stopped
          unless now
            logger.debug "Background Worker: breaking from loop"
            break
          end

          @task.call

          # Adjust the next time to run forward by @periods until it is in the future
          while next_time <= now
            next_time += period
          end
        rescue
          logger.debug "Background Worker Exception!"
          logger.debug $!.message
          logger.debug $!.backtrace
        end
      end
    end

    private

    # Waits until +time+, or until stopped. Returns the current time, or nil
    # once stopped. @keep_running is checked under the mutex +stop+ holds, so
    # a stop can't land between the check and the wait and be missed.
    def wait_until(time)
      @mutex.synchronize do
        while @keep_running
          now = Time.now
          return now if now >= time
          @stopped.wait(@mutex, time - now)
        end
        nil
      end
    end
  end
end
