require "./spec_helper"

describe YouPlot2::Parser do
  it "keeps palette indices and RGB colors as distinct CLI values" do
    {"0", "255", "#12aBcD", "light_white"}.each do |color|
      params = YouPlot2::Parameters.new
      YouPlot2::Parser.new(["bar", "--color", color], params, YouPlot2::Options.new).parse
      params.color.should eq(color)
    end
  end

  it "rejects out-of-range palette indices and malformed RGB colors" do
    {"256", "999999999999999999999999", "#f00", "#12345g"}.each do |color|
      expect_raises(YouPlot2::UsageError, /--color/) do
        YouPlot2::Parser.new(["bar", "--color", color],
          YouPlot2::Parameters.new, YouPlot2::Options.new).parse
      end
    end
  end

  it "keeps input paths on both sides of --" do
    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(["line", "first.tsv", "--", "second.tsv"], params, options)
    parser.parse
    parser.input_files.should eq(["first.tsv", "second.tsv"])
  end

  it "parses common and subcommand options after command" do
    argv = [
      "line",
      "-d,",
      "-w", "50",
      "-h", "15",
      "-t", "AirPassengers",
      "--xlim", "1950,1960",
      "--ylim", "0,600",
    ]

    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(argv, params, options)

    parser.parse

    parser.command.should eq("line")
    options.delimiter.should eq(',')
    params.width.should eq(50)
    params.height.should eq(15)
    params.title.should eq("AirPassengers")
    params.xlim.should eq({1950.0, 1960.0})
    params.ylim.should eq({0.0, 600.0})
    parser.input_files.should eq([] of String)
  end

  it "parses common options before subcommand" do
    argv = [
      "-d,",
      "line",
      "--xlim", "1,2",
      "input.csv",
    ]

    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(argv, params, options)

    parser.parse

    parser.command.should eq("line")
    options.delimiter.should eq(',')
    params.xlim.should eq({1.0, 2.0})
    parser.input_files.should eq(["input.csv"])
  end

  it "does not create output or pass files while parsing" do
    output_path = File.join(Dir.tempdir, "youplot2-parser-output-#{Process.pid}-#{Random.rand(1_000_000)}.txt")
    pass_path = File.join(Dir.tempdir, "youplot2-parser-pass-#{Process.pid}-#{Random.rand(1_000_000)}.txt")

    argv = ["line", "--output", output_path, "--pass", pass_path, "input.csv"]

    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(argv, params, options)

    begin
      parser.parse

      options.output_path.should eq(output_path)
      options.pass_path.should eq(pass_path)
      File.exists?(output_path).should be_false
      File.exists?(pass_path).should be_false
    ensure
      File.delete(output_path) if File.exists?(output_path)
      File.delete(pass_path) if File.exists?(pass_path)
    end
  end

  it "treats hyphen output targets as stdout" do
    argv = ["line", "-o", "-", "-O", "-", "-w", "17"]

    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(argv, params, options)

    parser.parse

    options.output.object_id.should eq(STDOUT.object_id)
    options.output_path.should be_nil
    options.pass.try(&.object_id).should eq(STDOUT.object_id)
    options.pass_path.should be_nil
    params.width.should eq(17)
    parser.input_files.should eq([] of String)
  end

  it "treats long hyphen output targets as stdout" do
    argv = ["line", "--output", "-", "--pass", "-", "-w", "17"]

    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(argv, params, options)

    parser.parse

    options.output.object_id.should eq(STDOUT.object_id)
    options.output_path.should be_nil
    options.pass.try(&.object_id).should eq(STDOUT.object_id)
    options.pass_path.should be_nil
    params.width.should eq(17)
    parser.input_files.should eq([] of String)
  end

  it "keeps file output targets as paths" do
    argv = ["line", "-o", "plot.txt", "-O", "data.tsv", "input.csv"]

    params = YouPlot2::Parameters.new
    options = YouPlot2::Options.new
    parser = YouPlot2::Parser.new(argv, params, options)

    parser.parse

    options.output.object_id.should eq(STDERR.object_id)
    options.output_path.should eq("plot.txt")
    options.pass.should be_nil
    options.pass_path.should eq("data.tsv")
    parser.input_files.should eq(["input.csv"])
  end
end

describe "plot height" do
  it "rejects explicit heights before or after commands with data-dependent height" do
    %w[bar barplot count c hist histogram box boxplot].each do |cmd|
      [[cmd, "-h", "5"], ["--height", "5", cmd]].each do |args|
        expect_raises(YouPlot2::UsageError, /--height/) do
          YouPlot2::Parser.new(args, YouPlot2::Parameters.new, YouPlot2::Options.new).parse
        end
      end
    end
  end
end
