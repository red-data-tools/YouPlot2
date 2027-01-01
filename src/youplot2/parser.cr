require "option_parser"

module YouPlot2
  class Parser
    private alias OptionRegistrar = Proc(OptionParser, Nil)

    getter command : String?
    getter input_files : Array(String)

    @command_options : OptionRegistrar?
    @executable_name : String

    def initialize(@argv : Array(String),
                   @params : Parameters,
                   @options : Options)
      @opt = OptionParser.new
      @executable_name = Path[PROGRAM_NAME].basename
      @command = nil
      @input_files = [] of String

      setup
    end

    def parse
      @opt.parse(@argv)

      if @params.height && height_from_data?
        raise UsageError.new("#{@command} does not support -h/--height. Height is determined by the data.")
      end

      # A non-option token without a recognized sub-command is treated
      # as an unknown command to keep compatibility with previous behavior.
      if @command.nil? && (arg = @input_files.first?) && arg !~ /^-/
        raise UsageError.new("unrecognized command '#{arg}'")
      end
    rescue ex : OptionParser::Exception
      raise UsageError.new(ex.message || "invalid command-line option", cause: ex)
    rescue ex : ArgumentError | IndexError
      raise UsageError.new(ex.message || "invalid command-line option", cause: ex)
    end

    def show_main_help(io : IO = STDOUT)
      io.puts main_help
    end

    # -----------------------------------------------------------------------
    private def main_help : String
      <<-BANNER

        Program: YouPlot2 (Tools for plotting on the terminal)
        Version: #{VERSION}
        Source:  https://github.com/red-data-tools/YouPlot2

        Usage:   #{@executable_name} <command> [options] [FILE ...]

        Plot each file separately. Use --combine for a single plot.
        Read standard input when no file is given or where FILE is -.

        Commands:
            barplot    bar           draw a horizontal barplot
            histogram  hist          draw a horizontal histogram
            lineplot   line          draw a line chart
            lineplots  lines         draw a line chart with multiple series
            scatter    s             draw a scatter plot
            density    d             draw a density plot
            boxplot    box           draw a horizontal boxplot
            count      c             plot the frequency of each value
            colors     color         show the list of available colors

        General options:
            --help                   show help (use COMMAND --help for options)
            --version                print the version of YouPlot2

        Examples:
            seq 100 | #{@executable_name} hist
            #{@executable_name} scatter -H data.tsv
            #{@executable_name} line -d , data.csv
        \n
        BANNER
    end

    private def setup
      add_common_options(@opt)
      add_subcommands

      add_help_option(@opt)
      add_version_option(@opt)

      @opt.unknown_args do |before_dash, after_dash|
        @input_files = before_dash + after_dash
      end
    end

    private def height_from_data? : Bool
      @command.in?("bar", "barplot", "count", "c", "hist", "histogram", "box", "boxplot")
    end

    private def add_common_options(opt : OptionParser)
      opt.on("-O", "--pass [FILE]",
        "pass input to stdout or FILE for pipeline use") do |v|
        set_pass_target(v)
      end

      opt.on("-o", "--output [FILE]",
        "write plot to FILE or stdout if FILE is omitted\n" \
        "(default without --output: stderr)") do |v|
        set_output_target(v)
      end

      opt.on("-d", "--delimiter DELIM",
        "field delimiter (default: TAB)") do |v|
        @options.delimiter = parse_delimiter(v)
      end

      opt.on("-H", "--headers", "input has a header row") do
        @options.headers = true
      end

      opt.on("--combine", "combine files into one plot\nread only one header row with --headers") do
        @options.combine = true
      end

      opt.on("-T", "--transpose", "transpose axes of input data") do
        @options.transpose = true
      end

      opt.on("-t", "--title STR", "plot title") do |v|
        @params.title = v
      end

      opt.on("--xlabel STR", "x-axis label") do |v|
        @params.xlabel = v
      end

      opt.on("--ylabel STR", "y-axis label") do |v|
        @params.ylabel = v
      end

      opt.on("-w", "--width INT", "number of characters per row") do |v|
        @params.width = parse_int_option("--width", v, min: 1)
      end

      height_help = height_from_data? ? "not supported (height is determined by the data)" : "number of rows"
      opt.on("-h", "--height INT", height_help) do |v|
        @params.height = parse_int_option("--height", v, min: 1)
      end

      opt.on("-b", "--border STR",
        "border style (solid, corners, barplot, bold,\n" \
        "double, ascii, dotted, none)") do |v|
        @params.border = v
      end

      opt.on("-m", "--margin INT", "spaces to the left of the plot") do |v|
        @params.margin = parse_int_option("--margin", v, min: 0)
      end

      opt.on("--padding INT", "spaces left and right of the plot") do |v|
        @params.padding = parse_int_option("--padding", v, min: 0)
      end

      opt.on("-c", "--color VAL", "color name, palette index 0..255, or #RRGGBB") do |v|
        @params.color = parse_color(v)
      end

      opt.on("--labels", "show labels (default)") { @params.labels = true }
      opt.on("--no-labels", "hide labels") { @params.labels = false }

      opt.on("-p", "--progress", "update one plot from all inputs [experimental]") do
        @options.progressive = true
      end

      opt.on("--debug", "print preprocessed data") do
        @options.debug = true
      end
    end

    private def set_pass_target(value : String) : Nil
      if value.empty? || value == "-"
        @options.pass = STDOUT
        @options.pass_path = nil
      else
        @options.pass = nil
        @options.pass_path = value
      end
    end

    private def set_output_target(value : String) : Nil
      if value.empty? || value == "-"
        @options.output = STDOUT
        @options.output_path = nil
      else
        @options.output = STDERR
        @options.output_path = value
      end
    end

    private def add_subcommands
      add_barplot_commands
      add_count_commands
      add_histogram_commands
      add_line_commands
      add_lines_commands
      add_scatter_commands
      add_density_commands
      add_boxplot_commands
      add_colors_commands
    end

    private def set_subcommand(cmd : String, options : OptionRegistrar)
      @command = cmd
      @command_options = options
      options.call(@opt)
    end

    private def help_for_command(cmd : String, options : OptionRegistrar) : String
      "\nUsage: #{@executable_name} #{cmd} [options] [FILE ...]\n\n" \
      "Plot each file separately. Use --combine for a single plot.\n" \
      "Read standard input when no file is given or where FILE is -.\n\n" \
      "Options for #{cmd}:\n" \
      "#{options_help(options)}\n\n" \
      "Common options:\n" \
      "#{common_options_help}"
    end

    private def options_help(options : OptionRegistrar) : String
      help = OptionParser.new
      help.summary_width = 23
      options.call(help)
      help.to_s
    end

    private def common_options_help : String
      help = OptionParser.new
      help.summary_width = 23
      add_common_options(help)
      add_help_option(help)
      add_version_option(help)
      help.to_s
    end

    private def add_help_option(opt : OptionParser)
      opt.on("--help", "print help") do
        if (cmd = @command) && (options = @command_options)
          puts help_for_command(cmd, options)
        else
          show_main_help
        end
        exit
      end
    end

    private def add_version_option(opt : OptionParser)
      opt.on("--version", "print version") do
        puts "#{@executable_name} #{VERSION}"
        exit
      end
    end

    private def add_commands(names : Array(String), description : String, &options : OptionRegistrar)
      names.each do |cmd|
        @opt.on(cmd, description) do
          set_subcommand(cmd, options)
        end
      end
    end

    private def add_barplot_commands
      add_commands(["barplot", "bar"], "draw a horizontal barplot") do |opt|
        add_fmt_yx(opt)
        add_xscale(opt)
        add_symbol(opt)
      end
    end

    private def add_count_commands
      add_commands(["count", "c"], "draw a barplot based on occurrences") do |opt|
        opt.on("-r", "--reverse", "reverse order") { @options.reverse = true }
        add_xscale(opt)
        add_symbol(opt)
      end
    end

    private def add_histogram_commands
      add_commands(["histogram", "hist"], "draw a horizontal histogram") do |opt|
        opt.on("-n", "--nbins INT", "approximate number of bins") do |v|
          @params.nbins = parse_int_option("--nbins", v, min: 1)
        end
        opt.on("--closed STR", "closed side of intervals (left [default], right)") do |v|
          @params.closed = v
        end
        add_xscale(opt)
        add_symbol(opt)
      end
    end

    private def add_line_commands
      add_commands(["lineplot", "line", "l"], "draw a line chart") do |opt|
        add_xlim(opt)
        add_ylim(opt)
        add_fmt_yx(opt)
        add_grid(opt)
        add_canvas(opt)
      end
    end

    private def add_lines_commands
      add_commands(["lineplots", "lines", "ls"], "draw a line chart with multiple series") do |opt|
        add_xlim(opt)
        add_ylim(opt)
        add_fmt_xyxy(opt)
        add_grid(opt)
        add_canvas(opt)
      end
    end

    private def add_scatter_commands
      add_commands(["scatter", "s"], "draw a scatter plot") do |opt|
        add_xlim(opt)
        add_ylim(opt)
        add_fmt_xyxy(opt)
        add_grid(opt)
        add_canvas(opt)
      end
    end

    private def add_density_commands
      add_commands(["density", "d"], "draw a density plot") do |opt|
        add_xlim(opt)
        add_ylim(opt)
        add_fmt_xyxy(opt)
        add_grid(opt)
        add_canvas(opt)
      end
    end

    private def add_boxplot_commands
      add_commands(["boxplot", "box"], "draw a horizontal boxplot") do |opt|
        add_xlim(opt)
      end
    end

    private def add_colors_commands
      add_commands(["colors", "color", "colours", "colour"], "show the list of available colors") do |opt|
        opt.on("-n", "--names", "show color names only") do
          @options.color_names = true
        end
      end
    end

    # ---- option group helpers -----------------------------------------------
    private def add_symbol(opt : OptionParser)
      opt.on("--symbol STR", "character for bar plots") do |v|
        @params.symbol = v
      end
    end

    private def add_xscale(opt : OptionParser)
      opt.on("--xscale STR", "scaling (identity, log10, ln, log2, sqrt, cbrt)") do |v|
        @params.xscale = v
      end
    end

    private def add_canvas(opt : OptionParser)
      opt.on("--canvas STR", "canvas type (braille, ascii, dot, block, density)") do |v|
        @params.canvas = v
      end
    end

    private def add_xlim(opt : OptionParser)
      opt.on("--xlim FLOAT,FLOAT", "x-axis range") do |v|
        @params.xlim = parse_range_option("--xlim", v)
      end
    end

    private def add_ylim(opt : OptionParser)
      opt.on("--ylim FLOAT,FLOAT", "y-axis range") do |v|
        @params.ylim = parse_range_option("--ylim", v)
      end
    end

    private def add_grid(opt : OptionParser)
      opt.on("--grid", "draw grid lines at origin (default)") { @params.grid = true }
      opt.on("--no-grid", "disable grid lines") { @params.grid = false }
    end

    private def add_fmt_xyxy(opt : OptionParser)
      opt.on("--fmt STR",
        "xyy  = x, y1, y2, y3, ... (default)\n" \
        "xyxy = x1, y1, x2, y2, ...") do |v|
        @options.fmt = v
      end
    end

    private def add_fmt_yx(opt : OptionParser)
      opt.on("--fmt STR", "column order (xy [default], yx)") do |v|
        @options.fmt = v
      end
    end

    private def parse_delimiter(value : String) : Char
      char = value[0]?
      raise UsageError.new("--delimiter requires a non-empty value") unless char
      char
    end

    private def parse_int_option(option : String, value : String, *, min : Int32) : Int32
      parsed = value.to_i?
      raise UsageError.new("#{option} must be an integer, got #{value.inspect}") unless parsed
      raise UsageError.new("#{option} must be at least #{min}, got #{parsed}") if parsed < min
      parsed
    end

    private def parse_range_option(option : String, value : String) : Tuple(Float64, Float64)
      parts = value.split(",", remove_empty: false)
      unless parts.size == 2
        raise UsageError.new("#{option} must be two comma-separated numbers, got #{value.inspect}")
      end

      lower = parts[0].to_f?
      upper = parts[1].to_f?
      unless lower && upper
        raise UsageError.new("#{option} must be two comma-separated numbers, got #{value.inspect}")
      end
      {lower, upper}
    end

    private def parse_color(value : String) : String
      if value.matches?(/\A[0-9]+\z/)
        index = value.to_i?
        unless index && 0 <= index <= 255
          raise UsageError.new("--color palette index must be 0..255, got #{value.inspect}")
        end
      elsif value.starts_with?('#') && !value.matches?(/\A#[0-9a-fA-F]{6}\z/)
        raise UsageError.new("--color RGB value must be #RRGGBB, got #{value.inspect}")
      end
      value
    end
  end
end
