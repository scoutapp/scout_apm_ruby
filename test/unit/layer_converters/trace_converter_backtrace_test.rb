require 'test_helper'

class TraceConverterBacktraceTest < Minitest::Test
  def root
    "/srv/app/current"
  end

  def parse(lines)
    converter = ScoutApm::LayerConverters::TraceConverter.allocate
    ScoutApm::Agent.instance.context.environment.stubs(:root).returns(root)
    converter.send(:backtrace_parser, lines)
  end

  def test_parses_old_and_ruby_34_frames
    frames = parse([
      "#{root}/app/controllers/users_controller.rb:10:in `index'",
      "#{root}/app/models/user.rb:12:in 'block in User#save'",
    ])

    assert_equal [
      { "file" => "app/controllers/users_controller.rb", "line" => "10", "function" => "index" },
      { "file" => "app/models/user.rb", "line" => "12", "function" => "block in save" },
    ], frames
  end

  def test_a_frame_without_a_method_is_kept_without_a_function
    frames = parse(["#{root}/app/models/user.rb:12"])

    assert_equal [{ "file" => "app/models/user.rb", "line" => "12", "function" => nil }], frames
  end

  # Code evaluated at line 0 has no line number, on any Ruby.
  def test_a_frame_without_a_line_number_is_kept_at_line_0
    frames = parse([
      "#{root}/app/models/user.rb:in `<main>'",
      "#{root}/app/models/user.rb:in 'User#save'",
    ])

    assert_equal [
      { "file" => "app/models/user.rb", "line" => "0", "function" => "<main>" },
      { "file" => "app/models/user.rb", "line" => "0", "function" => "save" },
    ], frames
  end

  def test_a_frame_that_does_not_parse_is_skipped_and_the_rest_kept
    frames = parse([
      "#{root}/app/models/odd.rb",
      "#{root}/app/models/user.rb:20:in `save'",
    ])

    assert_equal [{ "file" => "app/models/user.rb", "line" => "20", "function" => "save" }], frames
  end
end
