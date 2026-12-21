require 'json'
require 'time'

module ScoutApm
  module Utils
    # Opt-in diagnostics for "my traces have no backtraces" (or no method names
    # in them). Off unless SCOUT_BACKTRACE_DEBUG=true; when off, every hook is a
    # single boolean check.
    #
    #   SCOUT_BACKTRACE_DEBUG=true             log to the agent log (INFO, "[Scout Backtrace Debug]")
    #   SCOUT_BACKTRACE_DEBUG_FILE=/tmp/bt.log also append one JSON object per line there
    #   SCOUT_BACKTRACE_DEBUG_LIMIT=200        per-process cap on per-layer events (default 200);
    #                                          counters keep going and a summary is logged
    #                                          every 100 captured backtraces
    #
    # Events:
    #   environment  once per process: Ruby, agent version, the roots and the
    #                directory regex backtraces are matched against, and the
    #                frame format this Ruby produces
    #   decision     a layer slower than the backtrace threshold, or one that
    #                was captured as an N+1: captured or not, and why not
    #   summary_bt   the frames kept for the trace Summary view (sent as strings)
    #   span_bt      the frames kept for the trace Timeline (detailed trace)
    #   summary      running counts
    module BacktraceDebug
      PREFIX = "[Scout Backtrace Debug]".freeze
      SAMPLE = 3

      @mutex = Mutex.new
      @events = 0
      @counts = Hash.new(0)
      @environment_logged = false

      class << self
        def enabled?
          if @enabled.nil?
            @enabled = %w[1 true yes on].include?(ENV['SCOUT_BACKTRACE_DEBUG'].to_s.strip.downcase)
          end
          @enabled
        end

        # Called from TrackedRequest#stop_layer once the capture decision is made.
        def decision(tracked_request, layer, captured, threshold)
          slow = layer.total_exclusive_time > threshold
          return unless captured || slow
          # Controller and Job layers are always slow and never captured by design.
          return if !captured && ScoutApm::TrackedRequest::BACKTRACE_BLACKLIST.include?(layer.type)

          count(captured ? :captured : :not_captured)
          count(:captured_n_plus_one) if captured && !slow
          event("decision",
            "layer" => layer_name(layer),
            "exclusive_s" => layer.total_exclusive_time.round(4),
            "threshold_s" => threshold,
            "captured" => captured,
            "reason" => captured ? (slow ? "slow" : "n_plus_one") : tracked_request.backtrace_skip_reason(layer),
            "raw_frames" => captured && layer.backtrace ? layer.backtrace.size : nil)
          summary if captured && (@counts[:captured] % 100).zero?
        end

        # Called from ConverterBase#store_backtrace: the strings sent for the
        # trace Summary. If none survive, the app's frames weren't recognised.
        def summary_backtrace(layer, raw, kept)
          count(kept.empty? ? :summary_bt_empty : :summary_bt_kept)
          event("summary_bt",
            "layer" => layer_name(layer),
            "raw_frames" => raw.size,
            "kept" => kept.size,
            "kept_sample" => kept.first(SAMPLE),
            "method_parsed_by_server" => kept.first(SAMPLE).map { |f| f[/:in\s`(\w+)/, 1] },
            # Frames under the app root that the directory regex didn't keep
            # (a directory outside lib/ app/ config/ needs
            # backtrace_additional_directories).
            "under_root_not_kept" => raw.select { |f| f.start_with?(root.to_s) && !f.include?('/gems/') }.reject { |f| kept.any? { |k| f.include?(k.split(':').first) } }.first(SAMPLE),
            # When nothing was kept: the first frames that aren't from a gem or
            # Ruby itself, to compare with the root logged at startup.
            "first_non_gem_frames" => kept.empty? ? raw.reject { |f| f.include?('/gems/') || f.include?('/ruby/') || f.include?('<internal:') }.first(SAMPLE) : nil)
        end

        # Called from TraceConverter#backtrace_parser: the frames sent for the
        # trace Timeline.
        def span_backtrace(layer, frames, skipped)
          count(frames.empty? ? :span_bt_empty : :span_bt_kept)
          count(:span_frames_skipped, skipped.size)
          event("span_bt",
            "layer" => layer ? layer_name(layer) : nil,
            "kept" => frames.size,
            "skipped" => skipped.size,
            "functions" => frames.first(SAMPLE).map { |f| f["function"] },
            "skipped_sample" => skipped.first(SAMPLE))
        end

        def summary
          write("summary", @counts.dup)
        end

        # For tests.
        def reset!
          @enabled = nil
          @limit = nil
          @events = 0
          @counts = Hash.new(0)
          @environment_logged = false
        end

        def environment
          env = agent_context.environment
          config = agent_context.config
          rails_root = defined?(::Rails) && ::Rails.respond_to?(:root) && ::Rails.root ? ::Rails.root.to_s : nil
          sample = caller(0, 1).first.to_s
          {
            "ruby_version" => RUBY_VERSION,
            "ruby_platform" => RUBY_PLATFORM,
            "scout_apm_version" => ScoutApm::VERSION,
            "agent_root" => env.root.to_s,
            "agent_root_realpath" => realpath(env.root),
            "rails_root" => rails_root,
            "rails_root_realpath" => rails_root && realpath(rails_root),
            "cwd" => Dir.pwd,
            "scm_subdirectory" => env.scm_subdirectory,
            "backtrace_additional_directories" => config.value('backtrace_additional_directories'),
            "app_dir_regex" => ScoutApm::Utils::BacktraceParser.new([], env.root).app_dir_regex.source,
            "dev_trace" => agent_context.dev_trace_enabled?,
            "frame_sample" => sample,
            "ruby34_frame_format" => sample.include?(":in '"),
          }
        rescue => e
          { "error" => "#{e.class}: #{e.message}" }
        end

        private

        def event(name, data)
          log_environment_once
          @mutex.synchronize do
            @events += 1
            return if @events > limit
          end
          write(name, data)
          write("limit_reached", "limit" => limit, "note" => "per-layer events stop here; summaries continue") if @events == limit
        end

        def log_environment_once
          return if @environment_logged
          @mutex.synchronize do
            return if @environment_logged
            @environment_logged = true
          end
          write("environment", environment)
        end

        def write(name, data)
          payload = { "event" => name, "pid" => Process.pid, "at" => Time.now.utc.iso8601(3) }.merge(data)
          line = JSON.generate(payload)
          agent_context.logger.info("#{PREFIX} #{line}")
          if (path = ENV['SCOUT_BACKTRACE_DEBUG_FILE']) && !path.empty?
            File.open(path, "a") { |f| f.puts(line) }
          end
        rescue => e
          agent_context.logger.info("#{PREFIX} failed to write #{name}: #{e.class}: #{e.message}") rescue nil
        end

        def count(key, by = 1)
          @mutex.synchronize { @counts[key] += by }
        end

        def limit
          @limit ||= (Integer(ENV['SCOUT_BACKTRACE_DEBUG_LIMIT']) rescue 200)
        end

        def layer_name(layer)
          "#{layer.type}/#{layer.name}"
        end

        def root
          agent_context.environment.root
        end

        def realpath(path)
          File.realpath(path.to_s)
        rescue
          nil
        end

        def agent_context
          ScoutApm::Agent.instance.context
        end
      end
    end
  end
end
