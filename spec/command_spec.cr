require "./spec_helper"

SIMPLE_INPUT = "1\t2\n3\t4\n"

def temp_command_path(prefix : String) : String
  File.join(Dir.tempdir, "youplot2-#{prefix}-#{Process.pid}-#{Time.utc.to_unix_ms}-#{Random.rand(1_000_000)}.txt")
end

private class PassObservingOutput < IO::Memory
  getter pass_contents_at_flush = [] of String

  def initialize(@pass_path : String)
    super()
  end

  def flush
    @pass_contents_at_flush << File.read(@pass_path)
    super
  end
end

describe YouPlot2::Command do
  it "reads a one-row transposed input with headers as one series" do
    data = YouPlot2::DSV.parse("sample\t1\t2\n", '\t', true, true)
    data.headers.should eq(["sample"])
    data.series.should eq([["1", "2"]])
  end

  it "uses all input files around --" do
    first_path = temp_command_path("before-dash")
    second_path = temp_command_path("after-dash")
    begin
      File.write(first_path, "1\t2\n")
      File.write(second_path, "3\t4\n")
      command = YouPlot2::Command.new(["line", "--combine", first_path, "--", second_path])
      command.options.output = IO::Memory.new
      command.run
      command.data.try(&.series[0].size).should eq(2)
    ensure
      File.delete(first_path) if File.exists?(first_path)
      File.delete(second_path) if File.exists?(second_path)
    end
  end

  it "waits for transposed xy series before progressive plotting" do
    path = temp_command_path("progressive-xy")
    begin
      File.write(path, "1\t2\n3\t4\n")
      ["scatter", "lines", "density"].each do |kind|
        command = YouPlot2::Command.new([kind, "-T", "-p", path])
        command.options.output = IO::Memory.new
        command.run
        command.data.try(&.series.size).should eq(2)
      end
    ensure
      File.delete(path) if File.exists?(path)
    end
  end

  it "waits for complete xyxy pairs and rejects an unmatched final series" do
    path = temp_command_path("progressive-xyxy")
    begin
      File.write(path, "1\t2\n3\t4\n5\t6\n7\t8\n")
      complete = YouPlot2::Command.new(["scatter", "-T", "-p", "--fmt", "xyxy", path])
      complete.options.output = IO::Memory.new
      complete.run
      complete.data.try(&.series.size).should eq(4)

      File.write(path, "1\t2\n3\t4\n5\t6\n")
      incomplete = YouPlot2::Command.new(["scatter", "-T", "-p", "--fmt", "xyxy", path])
      incomplete.options.output = IO::Memory.new
      expect_raises(YouPlot2::DataError, /even number/) { incomplete.run }
    ensure
      File.delete(path) if File.exists?(path)
    end
  end

  it "uses the same header checks for batch and progressive input" do
    {"x,y\n1,2,3\n", "x,y,z\n1,2\n"}.each do |input|
      batch = expect_raises(YouPlot2::DataError) { render_plot("line", input) }
      progressive = expect_raises(YouPlot2::DataError) { render_plot("line", input, "-p") }
      progressive.message.should eq(batch.message)
    end
  end

  it "keeps transposed series names across progressive frames" do
    input = "x,1,2\na,3,4\nb,5,6\n"
    frames = render_plot("lines", input, "-T", "-p").split(/\e\[\d+F/)
    last_plot = frames.select(&.includes?('┌')).last.gsub(/\e\[[0-9;?]*[A-Za-z]/, "")
    last_plot.strip.should eq(render_plot("lines", input, "-T").strip)
  end

  it "updates inferred axis labels for each progressive transposed line plot" do
    input = "day,1,2\ntemperature,20,25\n"
    frames = render_plot("line", input, "-T", "-p").split(/\e\[\d+F/).select(&.includes?('┌'))

    frames.size.should eq(2)
    frames[0].should contain("day")
    frames[1].should contain("temperature")
    last_plot = frames[1].gsub(/\e\[[0-9;?]*[A-Za-z]/, "")
    last_plot.strip.should eq(render_plot("line", input, "-T").strip)
  end

  it "keeps an explicit axis label across progressive transposed line plots" do
    input = "day,1,2\ntemperature,20,25\n"
    frames = render_plot("line", input, "-T", "-p", "--ylabel", "Reading")
      .split(/\e\[\d+F/).select(&.includes?('┌'))

    frames.size.should eq(2)
    frames.count(&.includes?("Reading")).should eq(2)
  end

  it "waits for a complete quoted CSV record in progressive mode" do
    first_path = temp_command_path("csv-part-1")
    second_path = temp_command_path("csv-part-2")
    pass_path = temp_command_path("csv-pass")
    begin
      File.write(first_path, "\"alpha\n")
      File.write(second_path, "beta\",1\n")
      command = YouPlot2::Command.new(["bar", "-p", "-d,", "--pass", pass_path, first_path, second_path])
      command.options.output = IO::Memory.new
      command.run
      command.data.try(&.series[0]).should eq(["alpha\nbeta"])
      File.read(pass_path).should eq("\"alpha\nbeta\",1\n")
    ensure
      [first_path, second_path, pass_path].each do |path|
        File.delete(path) if File.exists?(path)
      end
    end
  end

  it "reports an unfinished quoted record at EOF" do
    path = temp_command_path("csv-unfinished")
    begin
      File.write(path, "\"alpha\nbeta")
      command = YouPlot2::Command.new(["bar", "-p", "-d,", path])
      command.options.output = IO::Memory.new
      expect_raises(YouPlot2::DataError, /Unclosed quote/) { command.run }
    ensure
      File.delete(path) if File.exists?(path)
    end
  end

  it "plots each file with its own header and keeps all input and plot output" do
    first_path = temp_command_path("multi-first")
    empty_path = temp_command_path("multi-empty")
    last_path = temp_command_path("multi-last")
    output_path = temp_command_path("multi-output")
    first = "x,cats\n1,2"
    last = "time,dogs\n20,50\n21,60\n"

    begin
      File.write(first_path, first)
      File.write(empty_path, "")
      File.write(last_path, last)
      File.write(output_path, "previous contents")
      YouPlot2::Command.new(["line", "-H", "-d,", "--output", output_path, "--pass", last_path,
                             first_path, empty_path, last_path]).run
      File.read(output_path).should eq(render_plot("line", first) + render_plot("line", last))
      File.read(last_path).should eq(first + last)
    ensure
      [first_path, empty_path, last_path, output_path].each do |path|
        File.delete(path) if File.exists?(path)
      end
    end
  end

  it "reads standard input and warns about missing files in argument order" do
    missing_path = temp_command_path("multi-missing")
    last_path = temp_command_path("multi-after-stdin")
    first = "day,value\n1,2\n"
    last = "month,total\n20,50\n"

    begin
      File.write(last_path, last)
      output = IO::Memory.new
      args = ["line", "-H", "-d,", "-", missing_path, last_path]
      command = YouPlot2::Command.new(args, stdin: IO::Memory.new(first), stderr: output)
      command.options.output = output
      command.run

      first_plot = render_plot("line", first)
      last_plot = render_plot("line", last)
      output.to_s.should start_with(first_plot + "YouPlot2: failed to read #{missing_path.inspect}")
      output.to_s.should end_with(last_plot)
    ensure
      File.delete(last_path) if File.exists?(last_path)
    end
  end

  it "reports no data if none of the files has input" do
    empty_path = temp_command_path("multi-only-empty")
    missing_path = temp_command_path("multi-only-missing")
    begin
      File.write(empty_path, "")
      stderr = IO::Memory.new
      YouPlot2.run(["line", empty_path, missing_path], stderr: stderr).should eq(1)
      stderr.to_s.should contain(missing_path.inspect)
      stderr.to_s.should contain("no data rows")
    ensure
      File.delete(empty_path) if File.exists?(empty_path)
    end
  end

  {"combined", "progressive"}.each do |mode|
    it "separates files without a trailing newline in #{mode} mode" do
      first_path = temp_command_path("boundary-first")
      empty_path = temp_command_path("boundary-empty")
      last_path = temp_command_path("boundary-last")
      pass_path = temp_command_path("boundary-pass")
      first = "label,value\r\nfirst,2"
      last = "second,4"
      combined = "#{first}\n#{last}"

      begin
        File.write(first_path, first)
        File.write(empty_path, "")
        File.write(last_path, last)
        args = ["bar", "-H", "-d,", "--pass", pass_path, first_path, empty_path, last_path]
        args << (mode == "progressive" ? "-p" : "--combine")
        command = YouPlot2::Command.new(args)
        output = IO::Memory.new
        command.options.output = output
        command.run

        command.data.try(&.series).should eq([["first", "second"], ["2", "4"]])
        expected = mode == "progressive" ? render_plot("bar", combined, "-p") : render_plot("bar", combined)
        output.to_s.should eq(expected)
        File.read(pass_path).should eq(first + last)
      ensure
        [first_path, empty_path, last_path, pass_path].each do |path|
          File.delete(path) if File.exists?(path)
        end
      end
    end
  end

  it "reads the input before opening --pass FILE" do
    input_path = temp_command_path("pass-input")
    output_path = temp_command_path("pass-output")
    original = SIMPLE_INPUT
    File.write(input_path, original)

    begin
      YouPlot2::Command.new(["line", "--output", output_path, "--pass", input_path, input_path]).run
      File.read(input_path).should eq(original)
    ensure
      File.delete(input_path) if File.exists?(input_path)
      File.delete(output_path) if File.exists?(output_path)
    end
  end

  it "reads the input before opening --output FILE" do
    input_path = temp_command_path("output-input")
    expected_output_path = temp_command_path("output-expected")
    original = SIMPLE_INPUT

    begin
      File.write(input_path, original)
      YouPlot2::Command.new(["line", "--output", expected_output_path, input_path]).run
      expected = File.read(expected_output_path)

      File.write(input_path, original)
      YouPlot2::Command.new(["line", "--output", input_path, input_path]).run

      File.read(input_path).should eq(expected)
    ensure
      File.delete(input_path) if File.exists?(input_path)
      File.delete(expected_output_path) if File.exists?(expected_output_path)
    end
  end

  it "keeps the raw data and the plot when both destinations name the same file" do
    input_path = temp_command_path("shared-input")
    output_path = temp_command_path("shared-output")
    symlink_path = temp_command_path("shared-symlink")
    hardlink_path = temp_command_path("shared-hardlink")
    input = "x,y\n1,2\n3,4\n"

    begin
      File.write(input_path, input)
      expected = input + render_plot("line", input)
      YouPlot2::Command.new(["line", "-H", "-d,", "--pass", output_path, "--output", output_path, input_path]).run
      File.read(output_path).should eq(expected)

      File.symlink(output_path, symlink_path)
      File.link(output_path, hardlink_path)
      dot_path = File.join(File.dirname(output_path), ".", File.basename(output_path))
      [dot_path, symlink_path, hardlink_path].each do |alias_path|
        File.write(output_path, "previous contents")
        YouPlot2::Command.new(["line", "-H", "-d,", "--pass", output_path, "--output", alias_path, input_path]).run
        File.read(alias_path).should eq(expected)
      end
    ensure
      [input_path, symlink_path, hardlink_path, output_path].each do |path|
        File.delete(path) if File.exists?(path)
      end
    end
  end

  it "flushes passed data before each progressive frame" do
    input_path = temp_command_path("progressive-flush-input")
    pass_path = temp_command_path("progressive-flush-pass")
    begin
      File.write(input_path, SIMPLE_INPUT)
      output = PassObservingOutput.new(pass_path)
      command = YouPlot2::Command.new(["line", "-p", "--pass", pass_path, input_path])
      command.options.output = output
      command.run

      output.pass_contents_at_flush.first(2).should eq(["1\t2\n", SIMPLE_INPUT])
      File.read(pass_path).should eq(SIMPLE_INPUT)
    ensure
      [input_path, pass_path].each do |path|
        File.delete(path) if File.exists?(path)
      end
    end
  end

  it "rejects progressive pass targets that alias any input before truncating them" do
    first_path = temp_command_path("progressive-first")
    input_path = temp_command_path("progressive-input")
    symlink_path = temp_command_path("progressive-symlink")
    hardlink_path = temp_command_path("progressive-hardlink")
    original = "1\t#{" " * 5_000}2\n" * 20

    begin
      File.write(first_path, SIMPLE_INPUT)
      File.write(input_path, original)
      File.symlink(input_path, symlink_path)
      File.link(input_path, hardlink_path)

      [input_path, symlink_path, hardlink_path].each do |pass_path|
        command = YouPlot2::Command.new(["line", "-p", "--pass", pass_path, first_path, input_path])
        command.options.output = IO::Memory.new
        ex = expect_raises(YouPlot2::UsageError) { command.run }
        (ex.message || "").should contain("progressive input file")
        File.read(input_path).should eq(original)
        File.read(first_path).should eq(SIMPLE_INPUT)
      end
    ensure
      [first_path, input_path, symlink_path, hardlink_path].each do |path|
        File.delete(path) if File.exists?(path)
      end
    end
  end

  it "reports a buffered output failure instead of reporting success" do
    if File.exists?("/dev/full")
      input_path = temp_command_path("full-input")
      begin
        File.write(input_path, SIMPLE_INPUT)
        stderr = IO::Memory.new
        status = YouPlot2.run(["line", "--output", "/dev/full", input_path], stderr: stderr)
        status.should eq(1)
        stderr.to_s.should contain("I/O error")
      ensure
        File.delete(input_path) if File.exists?(input_path)
      end
    end
  end
end
