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

  def test_a_frame_without_a_method_keeps_the_rest_of_the_backtrace
    frames = parse([
      "#{root}/app/models/user.rb:12",
      "#{root}/app/models/user.rb:20:in `save'",
    ])

    assert_equal [
      { "file" => "app/models/user.rb", "line" => "12", "function" => nil },
      { "file" => "app/models/user.rb", "line" => "20", "function" => "save" },
    ], frames
  end
end
