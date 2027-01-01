module YouPlot2
  class Command
    getter command : String?
    getter params : Parameters
    getter options : Options
    getter data : Data?

    def initialize(@argv : Array(String) = ARGV.dup, *, @stdin : IO = STDIN, @stderr : IO = STDERR)
      @params = Parameters.new
      @options = Options.new
      @command = nil
      @data = nil
      @progressive_headers = nil
      @progressive_series = [] of Array(String?)
      @progressive_row_count = 0
      @progressive_current_input = nil.as(IO?)
      @progressive_pending_record = ""
    end

    def run
      # The ensure block needs this value when parsing or plotting fails.
      completed = false
      parser = Parser.new(@argv, @params, @options)
      parser.parse

      @command = parser.command
      cmd = @command
      input_files = parser.input_files

      if cmd.nil?
        parser.show_main_help(STDERR)
      elsif ["colors", "color", "colours", "colour"].includes?(cmd)
        output_colors
      elsif options.progressive?
        process_progressive_input(input_files, cmd)
      else
        process_batch_inputs(input_files, cmd)
      end
      completed = true
    ensure
      finalize_streams(suppress_errors: !completed)
    end

    private def process_batch_inputs(input_files : Array(String), cmd : String)
      paths = input_files.empty? ? ["-"] : input_files
      if options.combine? || paths.size == 1
        process_input(paths.map { |path| read_input(path) }, cmd)
        return
      end

      # Read all sources before opening output paths that may alias an input.
      inputs = paths.map do |path|
        read_input(path)
      rescue ex : InputError
        raise ex unless ex.cause.is_a?(File::NotFoundError)
        ex
      end

      plotted = false
      inputs.each do |input|
        if input.is_a?(InputError)
          @stderr.puts "YouPlot2: #{input.message}"
        elsif !input.empty?
          process_input([input], cmd)
          plotted = true
        end
      end
      raise NoDataError.new("input contains no data rows") unless plotted
    end

    private def process_input(inputs : Array(String), cmd : String)
      inputs.each { |input| output_data(input) }
      @data = DSV.parse(join_inputs(inputs), options.delimiter, options.headers, options.transpose?)

      STDERR.puts @data.inspect if options.debug?

      plot = create_plot(cmd)
      output_plot(plot)
    end

    private def process_progressive_input(input_files : Array(String), cmd : String)
      previous_lines = 0
      # The ensure block restores the cursor if an earlier operation fails.
      cursor_hidden = false

      if options.output_path
        raise UsageError.new("progressive mode cannot write plots to --output FILE")
      end
      reject_progressive_input_overwrite(input_files)

      exit_reason = nil.as(Process::ExitReason?)
      Process.on_terminate do |reason|
        exit_reason = reason
        close_progressive_input(@progressive_current_input)
      end

      output_io.print "\e[?25l"
      cursor_hidden = true

      previous_lines = read_progressive_inputs(input_files, cmd, previous_lines) { !!exit_reason }
      unless exit_reason
        previous_lines = process_progressive_record(cmd, previous_lines, final: true)
        # Surface data errors when the stream ends before the first plot can be drawn.
        raise NoDataError.new("there are no values to plot") unless @data
        create_plot(cmd) if previous_lines.zero? || !progressive_ready?(cmd)
      end

      sanitize_progressive_output(previous_lines, cursor_hidden)
      cursor_hidden = false
      if reason = exit_reason
        exit progressive_exit_code(reason)
      end
    ensure
      sanitize_progressive_output(previous_lines || 0, cursor_hidden) if cursor_hidden
      @progressive_current_input = nil
      Process.restore_interrupts!
    end

    private def reject_progressive_input_overwrite(input_files : Array(String)) : Nil
      pass_path = options.pass_path
      return unless pass_path && File.exists?(pass_path)

      pass_info = File.info(pass_path)
      input_files.each do |input_path|
        next if input_path == "-"

        if pass_info.same_file?(File.info(input_path))
          raise UsageError.new("--pass FILE must not refer to a progressive input file: #{input_path.inspect}")
        end
      end
    rescue ex : File::Error
      raise InputError.new("failed to inspect progressive input or --pass FILE: #{ex.message}", cause: ex)
    end

    private def read_progressive_inputs(input_files : Array(String), cmd : String,
                                        previous_lines : Int32, &stop : -> Bool) : Int32
      if input_files.empty?
        return read_progressive_io(@stdin, cmd, previous_lines, stop)
      end

      input_files.each do |path|
        break if stop.call

        previous_lines = if path == "-"
                           read_progressive_io(@stdin, cmd, previous_lines, stop)
                         else
                           File.open(path) { |file| read_progressive_io(file, cmd, previous_lines, stop) }
                         end
      rescue ex : File::Error
        raise InputError.new("failed to read #{path.inspect}: #{ex.message}", cause: ex)
      end

      previous_lines
    end

    private def read_progressive_io(io : IO, cmd : String,
                                    previous_lines : Int32, stop : -> Bool) : Int32
      @progressive_current_input = io
      io.each_line(chomp: false) do |line|
        break if stop.call
        previous_lines = process_progressive_line(line, cmd, previous_lines)
      end

      previous_lines
    rescue ex : IO::Error
      return previous_lines if stop.call
      raise InputError.new("failed while reading progressive input: #{ex.message}", cause: ex)
    ensure
      @progressive_current_input = nil
    end

    private def progressive_exit_code(reason : Process::ExitReason) : Int32
      case reason
      when .interrupted?
        130
      when .session_ended?
        143
      when .terminal_disconnected?
        129
      else
        1
      end
    end

    private def close_progressive_input(input : IO?) : Nil
      return unless input
      input.close unless input.closed?
    rescue
      # The signal may arrive while the stream is already closing.
    end

    private def process_progressive_line(input : String, cmd : String, previous_lines : Int32) : Int32
      output_data(input)
      @progressive_pending_record += '\n' if needs_file_separator?(@progressive_pending_record, input)
      @progressive_pending_record += input
      process_progressive_record(cmd, previous_lines)
    end

    private def process_progressive_record(cmd : String, previous_lines : Int32, *, final : Bool = false) : Int32
      return previous_lines if @progressive_pending_record.empty?
      rows = parse_progressive_rows(@progressive_pending_record, final)
      return previous_lines unless rows
      @progressive_pending_record = ""

      rows.each do |row|
        @data = progressive_update_data(row)
        next unless @data
        next unless progressive_ready?(cmd)

        STDERR.puts @data.inspect if options.debug?

        begin
          plot = create_plot(cmd)
        rescue NoDataError
          next
        end
        previous_lines = output_plot_progressive(plot)
        output_io.print "\e[#{previous_lines}F" if previous_lines > 0
      end
      previous_lines
    end

    private def sanitize_progressive_output(previous_lines : Int32, cursor_hidden : Bool) : Nil
      return if options.output.closed?

      if previous_lines > 0
        output_io.print "\e[#{previous_lines}E"
      end
      output_io.print "\e[0J"
      output_io.print "\e[?25h" if cursor_hidden
      output_io.flush
    end

    private def parse_progressive_rows(input : String, final : Bool) : Array(Array(String?))?
      DSV.parse_rows(input, options.delimiter)
    rescue ex : CSV::Error
      return if !final && ex.message.to_s.starts_with?("Unclosed quote")
      raise DataError.new("failed to parse progressive input row: #{ex.message}", cause: ex)
    end

    private def progressive_ready?(cmd : String) : Bool
      return true unless options.transpose?
      return true unless {"scatter", "s", "density", "d", "lines", "lineplots", "ls"}.includes?(cmd)
      count = @progressive_series.size
      count >= 2 && (options.fmt != "xyxy" || count.even?)
    end

    private def progressive_update_data(row : Array(String?)) : Data?
      if options.transpose?
        if options.headers
          headers = @progressive_headers ||= [] of String
          headers << (row[0]? || "")
          @progressive_series << row[1..]
        else
          @progressive_series << row
        end
      elsif options.headers && @progressive_headers.nil?
        @progressive_headers = row.map { |value| value || "" }
        return
      else
        append_progressive_columns(row)
      end

      DSV.build_data(@progressive_headers, @progressive_series)
    end

    private def append_progressive_columns(row : Array(String?)) : Nil
      if row.size > @progressive_series.size
        (@progressive_series.size...row.size).each do
          @progressive_series << Array(String?).new(@progressive_row_count, nil)
        end
      end

      @progressive_series.each_with_index do |series, i|
        series << row[i]?
      end

      @progressive_row_count += 1
    end

    private def create_plot(cmd : String) : ::UnicodePlot::Plot
      # Inferred labels belong to the current plot or progressive frame.
      params = @params.dup

      case cmd
      when "bar", "barplot"
        Backends::UnicodePlot.barplot(data!, params, options.fmt)
      when "count", "c"
        Backends::UnicodePlot.barplot(data!, params, count: true, reverse: options.reverse?)
      when "hist", "histogram"
        Backends::UnicodePlot.histogram(data!, params)
      when "line", "lineplot", "l"
        Backends::UnicodePlot.line(data!, params, options.fmt)
      when "lines", "lineplots", "ls"
        Backends::UnicodePlot.lines(data!, params, options.fmt)
      when "scatter", "s"
        Backends::UnicodePlot.scatter(data!, params, options.fmt)
      when "density", "d"
        Backends::UnicodePlot.density(data!, params, options.fmt)
      when "box", "boxplot"
        Backends::UnicodePlot.boxplot(data!, params)
      else
        raise UsageError.new("unrecognized command '#{cmd}'")
      end
    end

    private def output_colors
      output_io.print(Backends::UnicodePlot.colors(options.color_names?))
    end

    private def data! : Data
      @data || raise DataError.new("no data loaded")
    end

    private def read_input(path : String) : String
      return @stdin.gets_to_end if path == "-"

      File.read(path)
    rescue ex : File::Error
      raise InputError.new("failed to read #{path.inspect}: #{ex.message}", cause: ex)
    end

    private def join_inputs(inputs : Array(String)) : String
      return inputs.first if inputs.size == 1

      # Parse multiple files as one dataset, with a line break at each file boundary.
      String.build do |io|
        previous = ""
        inputs.each do |input|
          next if input.empty?

          io << '\n' if needs_file_separator?(previous, input)
          io << input
          previous = input
        end
      end
    end

    private def needs_file_separator?(previous : String, following : String) : Bool
      return false if previous.empty? || previous.ends_with?('\n') || previous.ends_with?('\r')

      !following.starts_with?('\n') && !following.starts_with?('\r')
    end

    private def output_data(input : String)
      if io = pass_io
        io.print(input)
        io.flush if options.progressive?
      end
    end

    private def output_plot(plot : ::UnicodePlot::Plot)
      ::UnicodePlot.show_plot(output_io, plot)
      output_io.puts
    end

    private def output_plot_progressive(plot : ::UnicodePlot::Plot) : Int32
      buffer = IO::Memory.new
      ::UnicodePlot.show_plot(buffer, plot, use_color: output_io.tty?)
      lines = buffer.to_s.lines

      lines.each do |line|
        output_io.print line.chomp
        output_io.print "\e[0K"
        output_io.puts
      end
      output_io.print "\e[0J"
      output_io.flush

      lines.size
    end

    private def pass_io : IO?
      if io = options.pass
        return io
      end

      if path = options.pass_path
        options.pass = open_output_file(path, "--pass")
      end
    end

    private def output_io : IO
      if options.output.object_id == STDERR.object_id
        if path = options.output_path
          options.output = open_output_file(path, "--output", reuse: options.pass)
        end
      end

      options.output
    end

    private def open_output_file(path : String, option : String, *, reuse : IO? = nil) : IO
      # Compare file identities before opening a second path that could truncate the pass file.
      if reuse.is_a?(File) && (info = File.info?(path)) && info.same_file?(reuse.info)
        return reuse
      end

      File.open(path, "w")
    rescue ex : File::Error
      raise InputError.new("failed to open #{path.inspect} from #{option}: #{ex.message}", cause: ex)
    end

    private def finalize_streams(*, suppress_errors : Bool) : Nil
      first_error = nil.as(Exception?)
      streams = [options.output] of IO
      if io = options.pass
        streams << io unless streams.any? { |stream| stream.object_id == io.object_id }
      end
      streams.each do |stream|
        stream.flush
      rescue ex
        first_error ||= ex
      ensure
        unless stream.object_id == STDOUT.object_id || stream.object_id == STDERR.object_id || stream.closed?
          begin
            stream.close
          rescue ex
            first_error ||= ex
          end
        end
      end
      raise first_error if first_error && !suppress_errors
    end
  end
end
