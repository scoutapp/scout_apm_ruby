# Provide a background thread queue to do the processing of
# TrackedRequest objects, to remove it from the hot-path of returning a
# web response

module ScoutApm
  class BackgroundRecorder
    attr_reader :context

    attr_reader :queue
    attr_reader :thread

    def initialize(context)
      @context = context
      @queue = Queue.new
      @mutex = Mutex.new
    end

    def logger
      context.logger
    end

    # Returns self, or nil when the thread can't start now: under the same
    # conditions as the agent's own threads (AgentContext#may_start_threads?),
    # or when creating it just failed.
    def start
      @mutex.synchronize do
        unless running?
          return nil unless context.may_start_threads? && !(@retry_at && Time.now < @retry_at)
          logger.info("Starting BackgroundRecorder")
          @thread = Thread.new(&method(:thread_func))
        end
      end
      self
    rescue ThreadError => e
      @retry_at = Time.now + ScoutApm::Agent::THREAD_RETRY_DELAY
      logger.debug("Couldn't start the BackgroundRecorder thread, recording inline: #{e.message}")
      nil
    end

    def stop
      @thread.kill if @thread
    end

    def running?
      @thread && @thread.alive?
    end

    # The thread starts on the first real request (one with a Controller or
    # Job layer). Anything else, such as database calls while a preloading
    # master boots, is recorded inline until then.
    def record!(request)
      if running? || (request.real_request? && start)
        @queue.push(request)
      else
        request.record!
      end
    end

    def thread_func
      while req = queue.pop
        begin
          logger.debug("recording in thread. Queue size: #{queue.size}")
          # For now, just proxy right back into the TrackedRequest object's record function
          req.record!
        rescue => e
          logger.warn("Error in BackgroundRecorder - #{e.message} : #{e.backtrace}")
        end
      end
    end
  end
end
