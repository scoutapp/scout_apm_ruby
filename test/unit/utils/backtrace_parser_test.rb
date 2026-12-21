require 'test_helper'
require 'scout_apm/utils/backtrace_parser'

class BacktraceParserTest < Minitest::Test

  ################################################################################
  # Helpers

  def root
    "/Users/scout/secret-next-big-thing/current"
  end

  def raw_backtrace(count=10)
    count.times.map {|i| "#{root}/app/controllers/best_#{i}_controller.rb"}
  end

  ################################################################################
  # Tests

  def test_maxes_at_APP_FRAMES
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root).call

    assert_equal ScoutApm::Utils::BacktraceParser::APP_FRAMES, result.length
  end

  def test_picks_off_top_of_trace
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root).call

    assert_equal false, (result[0] =~ %r|app/controllers/best_0_controller.rb|).nil?
    assert_equal false, (result[1] =~ %r|app/controllers/best_1_controller.rb|).nil?
    assert_equal false, (result[2] =~ %r|app/controllers/best_2_controller.rb|).nil?
  end

  def test_trims_off_root_dir
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root).call

    result.each do |r|
      assert_equal true, (r =~ %r|#{root}|).nil?
    end
  end

  def test_calls_scm_relative_path
    ScoutApm::Utils::Scm.expects(:relative_scm_path).at_least_once
    assert ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root).call
  end

  def test_works_on_shorter_backtraces
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace(1), root).call

    assert_equal 1, result.length
  end

  def test_works_with_no_in_app_frames
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, "/Users/scout/different-secrets").call
    assert_equal 0, result.length
  end

  def test_excludes_vendor_paths
    raw_backtrace = [
      "#{root}/vendor/ruby/thing.rb",
      "#{root}/app/controllers/users_controller.rb",
      "#{root}/vendor/ruby/thing.rb",
      "#{root}/config/initializers/inject_something.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root).call

    assert_equal 2, result.length
    assert_equal false, (result[0] =~ %r|app/controllers/users_controller.rb|).nil?
    assert_equal false, (result[1] =~ %r|config/initializers/inject_something.rb|).nil?
  end

  ################################################################################
  # Additional directories tests

  def test_with_empty_additional_directories
    raw_backtrace = [
      "#{root}/app/controllers/users_controller.rb",
      "#{root}/engines/my_engine/app/models/thing.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, []).call

    assert_equal 1, result.length
    assert_equal false, (result[0] =~ %r|app/controllers/users_controller.rb|).nil?
  end

  def test_with_single_additional_directory
    raw_backtrace = [
      "#{root}/engines/my_engine/app/models/thing.rb",
      "#{root}/app/controllers/users_controller.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['engines']).call

    assert_equal 2, result.length
    assert_equal false, (result[0] =~ %r|engines/my_engine/app/models/thing.rb|).nil?
    assert_equal false, (result[1] =~ %r|app/controllers/users_controller.rb|).nil?
  end

  def test_with_multiple_additional_directories
    raw_backtrace = [
      "#{root}/foo/something.rb",
      "#{root}/bar/something_else.rb",
      "#{root}/app/controllers/users_controller.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['foo', 'bar']).call

    assert_equal 3, result.length
    assert_equal false, (result[0] =~ %r|foo/something.rb|).nil?
    assert_equal false, (result[1] =~ %r|bar/something_else.rb|).nil?
    assert_equal false, (result[2] =~ %r|app/controllers/users_controller.rb|).nil?
  end

  def test_default_directories_still_work_with_additional_dirs
    raw_backtrace = [
      "#{root}/lib/utilities.rb",
      "#{root}/app/models/user.rb",
      "#{root}/config/initializers/setup.rb",
      "#{root}/engines/core/lib/core.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['engines']).call

    assert_equal 4, result.length
    assert_equal false, (result[0] =~ %r|lib/utilities.rb|).nil?
    assert_equal false, (result[1] =~ %r|app/models/user.rb|).nil?
    assert_equal false, (result[2] =~ %r|config/initializers/setup.rb|).nil?
    assert_equal false, (result[3] =~ %r|engines/core/lib/core.rb|).nil?
  end

  def test_additional_directory_with_special_regex_characters
    raw_backtrace = [
      "#{root}/my.engine/lib/something.rb",
      "#{root}/app/controllers/users_controller.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['my.engine']).call

    assert_equal 2, result.length
    assert_equal false, (result[0] =~ %r|my\.engine/lib/something.rb|).nil?
    assert_equal false, (result[1] =~ %r|app/controllers/users_controller.rb|).nil?
  end

  def test_additional_directory_does_not_match_similar_names
    # Ensure "my.engine" doesn't match "myXengine" (the dot should be escaped)
    raw_backtrace = [
      "#{root}/myXengine/lib/something.rb",
      "#{root}/app/controllers/users_controller.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['my.engine']).call

    assert_equal 1, result.length
    assert_equal false, (result[0] =~ %r|app/controllers/users_controller.rb|).nil?
  end

  def test_backtrace_entirely_within_single_additional_directory
    # Backtrace originates entirely from an additional directory with no default dirs
    raw_backtrace = [
      "#{root}/engines/core/lib/core/base.rb",
      "#{root}/engines/core/app/models/engine_model.rb",
      "#{root}/engines/auth/lib/auth/strategy.rb",
      "#{root}/vendor/bundle/gems/some_gem.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['engines']).call

    assert_equal 3, result.length
    assert_equal false, (result[0] =~ %r|engines/core/lib/core/base.rb|).nil?
    assert_equal false, (result[1] =~ %r|engines/core/app/models/engine_model.rb|).nil?
    assert_equal false, (result[2] =~ %r|engines/auth/lib/auth/strategy.rb|).nil?
  end

  def test_backtrace_entirely_within_multiple_additional_directories
    # Backtrace spans multiple additional directories with no default dirs
    raw_backtrace = [
      "#{root}/engines/billing/lib/invoice.rb",
      "#{root}/components/shared/helpers.rb",
      "#{root}/plugins/analytics/tracker.rb",
      "#{root}/vendor/bundle/gems/external.rb",
    ]
    result = ScoutApm::Utils::BacktraceParser.new(raw_backtrace, root, ['engines', 'components', 'plugins']).call

    assert_equal 3, result.length
    assert_equal false, (result[0] =~ %r|engines/billing/lib/invoice.rb|).nil?
    assert_equal false, (result[1] =~ %r|components/shared/helpers.rb|).nil?
    assert_equal false, (result[2] =~ %r|plugins/analytics/tracker.rb|).nil?
  end

  ################################################################################
  # Ruby 3.4 frame format

  LEGACY_FRAMES = {
    "app/models/user.rb:12:in 'User#save'" => "app/models/user.rb:12:in `save'",
    "app/models/user.rb:12:in 'block in User#save'" => "app/models/user.rb:12:in `block in save'",
    "app/models/user.rb:12:in 'block (2 levels) in Admin::User.import'" => "app/models/user.rb:12:in `block (2 levels) in import'",
    "app/models/user.rb:12:in 'Integer#+'" => "app/models/user.rb:12:in `+'",
    "app/models/user.rb:12:in 'Comparable#<=>'" => "app/models/user.rb:12:in `<=>'",
    "app/models/user.rb:12:in 'User#valid?'" => "app/models/user.rb:12:in `valid?'",
    "app/models/user.rb:12:in 'User#[]='" => "app/models/user.rb:12:in `[]='",
    # Owners Ruby 3.4 and 4.0 don't write (they leave anonymous and
    # singleton-class owners out), stripped anyway.
    "app/models/user.rb:12:in '#<Class:0x000000012345>#call'" => "app/models/user.rb:12:in `call'",
    "app/models/user.rb:12:in 'Foo::<Class:Bar>#x'" => "app/models/user.rb:12:in `x'",
    "app/models/user.rb:12:in '#<Class:#<Foo:0x1>>.meth'" => "app/models/user.rb:12:in `meth'",
    "app/models/user.rb:12:in 'block in Foo::<Class:Bar>#x'" => "app/models/user.rb:12:in `block in x'",
    "app/models/user.rb:12:in 'helper'" => "app/models/user.rb:12:in `helper'",
    "app/models/user.rb:12:in '<main>'" => "app/models/user.rb:12:in `<main>'",
    "app/models/user.rb:12:in '<class:User>'" => "app/models/user.rb:12:in `<class:User>'",
    "app/models/user.rb:12:in 'block in <class:User>'" => "app/models/user.rb:12:in `block in <class:User>'",
    # Code evaluated at line 0 has no line number.
    "app/models/user.rb:in 'User#save'" => "app/models/user.rb:in `save'",
    "app/models/user.rb:in '<main>'" => "app/models/user.rb:in `<main>'",
    # Already in the old format, or no method at all: left alone.
    "app/models/user.rb:12:in `save'" => "app/models/user.rb:12:in `save'",
    "app/models/user.rb:12:in `rescue in save'" => "app/models/user.rb:12:in `rescue in save'",
    "app/models/user.rb:12" => "app/models/user.rb:12",
  }

  def test_legacy_frame_rewrites_ruby_34_frames_to_the_old_format
    LEGACY_FRAMES.each do |frame, expected|
      assert_equal expected, ScoutApm::Utils::BacktraceParser.legacy_frame(frame), frame
    end
  end

  # Frames from the Ruby running the tests, whatever its version, come out in
  # the old format, with the method name the server reads (/:in\s`(\w+)/).
  # A named module, so on Ruby 3.4+ the raw frames carry an owner to strip.
  module BacktraceProbe; end
  BacktraceProbe.module_eval(<<-RUBY, "/Users/scout/secret-next-big-thing/current/app/models/backtrace_probe.rb", 1)
    def self.direct
      caller(0, 1)
    end

    def self.in_block
      [1].map { caller(0, 1) }.first
    end
  RUBY

  def test_frames_from_this_ruby_come_out_in_the_old_format
    raw = BacktraceProbe.direct + BacktraceProbe.in_block
    if Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("3.4")
      assert_match(/:in 'BacktraceParserTest::BacktraceProbe\.direct'\z/, raw[0])
    end

    result = ScoutApm::Utils::BacktraceParser.new(raw, root).call

    assert_equal [
      "app/models/backtrace_probe.rb:2:in `direct'",
      "app/models/backtrace_probe.rb:6:in `block in in_block'",
    ], result
    assert_equal "direct", result[0][/:in\s`(\w+)/, 1]
  end
end
