# Checks, inside a Rails app, whether Scout can turn the app's backtraces into
# frames it will show. Works with any scout_apm version the app has bundled
# (4.x onwards), so it can be used to compare versions or bisect.
#
#   cd /path/to/your/app
#   bin/rails runner /path/to/scout_apm_ruby/script/backtrace_check.rb
#
# It builds a frame exactly as this Ruby writes them, for a file the app really
# loaded (ApplicationController's source file), then runs it through:
#
#   1. the agent's BacktraceParser   - keeps frames under the app root (trace Summary)
#   2. the agent's TraceConverter    - turns them into file/line/function (trace Timeline)
#   3. Scout's server-side regex     - reads the method name shown in the Summary
#
# Exit status: 0 = backtraces will show, 1 = they won't (the output says which
# step and why), 125 = couldn't run the check. That matches `git bisect run`;
# see script/bisect_backtraces.

SERVER_METHOD_REGEX = /:in\s`(\w+)/ # SlowTree::CallerArrayToBacktrace in the Scout app

def say(label, value)
  puts format("  %-34s %s", label, value.inspect)
end

def finish(code, message)
  puts
  puts message
  exit code
end

begin
  require 'scout_apm'
rescue LoadError => e
  finish 125, "SKIP: scout_apm isn't in this app's bundle (#{e.message})"
end

context = ScoutApm::Agent.instance.context
agent_root = context.environment.root.to_s
rails_root = defined?(Rails) && Rails.root ? Rails.root.to_s : nil
additional = context.config.value('backtrace_additional_directories') rescue nil

# A file the app really loaded, at the path Ruby recorded for it. Frames use
# this path, so it reveals a root mismatch (symlinked releases, a different
# working directory) that Rails.root alone wouldn't.
loaded_file =
  begin
    klass = Object.const_get("ApplicationController")
    if Object.respond_to?(:const_source_location)
      Object.const_source_location("ApplicationController")&.first
    else
      klass.instance_methods(false).map { |m| klass.instance_method(m).source_location&.first }.compact.first
    end
  rescue NameError
    nil
  end
loaded_file ||= File.join(rails_root || agent_root, "app/controllers/application_controller.rb")

# A real frame from this Ruby, so the quoting and method label are exactly what
# this Ruby produces, moved onto the app's file.
# Named, so 3.4-style frames carry an owner ('block in ScoutBacktraceProbe#probe')
# the way the app's own methods do.
unless defined?(ScoutBacktraceProbe)
  class ScoutBacktraceProbe
    def probe
      [1].map { caller(0, 1).first }.first
    end
  end
end
probe_frame = ScoutBacktraceProbe.new.probe
label = probe_frame[/:in (.*)\z/, 1]
frame = "#{loaded_file}:42:in #{label}"
frames = [frame, "#{loaded_file}:7:in #{label.sub(/block in /, '')}"]

puts "Scout backtrace check"
say "ruby", RUBY_VERSION
say "scout_apm", (Gem.loaded_specs["scout_apm"]&.version&.to_s || ScoutApm::VERSION)
say "scout_apm source", Gem.loaded_specs["scout_apm"]&.full_gem_path
say "agent root", agent_root
say "Rails.root", rails_root
say "agent root (realpath)", (File.realpath(agent_root) rescue nil)
say "app file as loaded", loaded_file
say "backtrace_additional_directories", additional
say "frame format", frame

problems = []

# 1. Summary: the agent keeps frames under its root in lib/ app/ config/.
kept = ScoutApm::Utils::BacktraceParser.new(frames).call
say "1. agent keeps (Summary)", kept
if kept.empty?
  problems << "1. The agent dropped the app's own frames: #{loaded_file.inspect} isn't under the agent root " \
              "#{agent_root.inspect} in lib/, app/ or config/#{additional ? " (or #{additional.inspect})" : ''}. " \
              "Traces will have no app backtraces at all."
end

# 2. Timeline: the detailed trace converter turns frames into file/line/function.
spans =
  begin
    converter = ScoutApm::LayerConverters::TraceConverter.allocate
    converter.send(:backtrace_parser, frames)
  rescue => e
    e
  end
say "2. agent span frames (Timeline)", spans.is_a?(Exception) ? "#{spans.class}: #{spans.message}" : spans
if kept.any? && (spans.is_a?(Exception) || spans.nil? || spans.empty?)
  problems << "2. The agent's TraceConverter can't parse this Ruby's frames (#{spans.is_a?(Exception) ? spans.class : 'none kept'}), " \
              "so every Timeline span's backtrace is dropped. Ruby 3.4 changed `foo' to 'Klass#foo' in frames; " \
              "fixed on the scout_apm_ruby branch ruby34-backtraces."
end

# 3. Summary method names: what the Scout server reads from each frame.
methods = kept.map { |f| f[SERVER_METHOD_REGEX, 1] }
say "3. method the server reads", methods
if kept.any? && methods.all?(&:nil?)
  problems << "3. Scout's server can't read a method name from these frames, so the Summary shows " \
              "\"file in  at line N\" with no method. Same Ruby 3.4 frame change; the branch above sends the old format."
end

if problems.empty?
  finish 0, "GOOD: backtraces from this app will show in Scout, with method names."
else
  finish 1, "BAD:\n  " + problems.join("\n  ")
end
