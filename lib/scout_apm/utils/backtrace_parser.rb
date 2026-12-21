require 'scout_apm/environment'

# Given a call stack Array, grabs the first +APP_FRAMES+ callers within the
# application root directory.
#
module ScoutApm
  module Utils
    class BacktraceParser
      # will return this many backtrace frames from the app stack.
      APP_FRAMES = 8

      attr_reader :call_stack

      # call_stack - an +Array+ of calls, typically generated via the +caller+ method.
      # Example single line:
      # "/Users/dlite/.rvm/rubies/ruby-2.4.5/lib/ruby/2.4.0/irb/workspace.rb:87:in `eval'"
      # additional_dirs - an +Array+ of additional directory names to include beyond lib/, app/, and config/
      def initialize(call_stack, root=ScoutApm::Agent.instance.context.environment.root, additional_dirs=ScoutApm::Agent.instance.context.config.value('backtrace_additional_directories'))
        @call_stack = call_stack
        # We can't use a constant as it'd be too early to fetch environment info
        #
        # This regex looks for files under the app root, inside lib/, app/, and
        # config/ dirs (plus any additional configured directories), and captures the path under root.
        base_dirs = %w[lib app config]
        all_dirs = base_dirs + Array(additional_dirs)
        dir_pattern = all_dirs.map { |d| Regexp.escape(d) + "/" }.join("|")
        @@app_dir_regex = %r[#{root}/((?:#{dir_pattern}).*)]
      end

      def call
        stack = []
        call_stack.each do |c|
          if m = c.match(@@app_dir_regex)
            stack << ScoutApm::Utils::Scm.relative_scm_path(self.class.legacy_frame(m[1]))
            break if stack.size == APP_FRAMES
          end
        end
        stack
      end

      # Ruby 3.4 changed how backtrace frames name the method:
      #
      #   Ruby 3.3:  app/models/user.rb:12:in `block in save'
      #   Ruby 3.4:  app/models/user.rb:12:in 'block in User#save'
      #
      # Scout's server reads the method name from the old format (a backtick,
      # then a bare method name), and agents before this change dropped
      # detailed trace backtraces they couldn't parse. So rewrite 3.4-style
      # frames into the pre-3.4 format, and the payload looks the same on
      # every Ruby. (3.4 also stopped writing "rescue in" and "ensure in"
      # labels; those frames name the method itself, which is fine.)
      #
      # Code evaluated at line 0 has no line number on any Ruby:
      # "app/models/user.rb:in '<main>'".
      RUBY34_FRAME = /\A(.*):in '(.*)'\z/
      # The owner Ruby 3.4 puts before the method: "User#", "Admin::User.".
      # Ruby 3.4 and 4.0 leave anonymous and singleton-class owners out of
      # the label, but "#<Class:0x...>#" or "Foo::<Class:Bar>#" are stripped
      # too in case one turns up. Only stripped from the last label segment.
      RUBY34_OWNER = /(\A|\bin )(?:#?<[^>]*>|[^\s#.<])+[#.](?=\S+\z)/

      def self.legacy_frame(frame)
        m = frame.match(RUBY34_FRAME)
        return frame unless m

        label = m[2].sub(RUBY34_OWNER, '\1')
        "#{m[1]}:in `#{label}'"
      end
    end
  end
end
