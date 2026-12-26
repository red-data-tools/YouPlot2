require "spec"
require "../src/youplot2"

def render_plot(command : String, input : String, *options) : String
  file = File.tempfile("youplot2-plot", ".csv")
  file.print(input)
  file.close

  output = IO::Memory.new
  arguments = [command, "-H", "-d,"]
  arguments.concat(options)
  arguments << file.path
  cli = YouPlot2::Command.new(arguments)
  cli.options.output = output
  cli.run
  output.to_s
ensure
  if file
    file.close unless file.closed?
    File.delete(file.path)
  end
end
