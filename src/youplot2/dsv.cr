require "csv"
require "colorize"

module YouPlot2
  # Parses DSV (delimiter-separated values) text into a Data struct.
  module DSV
    extend self

    def parse(input : String, delimiter : Char, headers : Bool?, transpose : Bool) : Data
      rows = parse_rows(input, delimiter)
      raise NoDataError.new("input contains no data rows") if rows.empty?

      hdrs = get_headers(rows, headers, transpose)
      series = get_series(rows, headers, transpose)
      build_data(hdrs, series)
    rescue ex : CSV::Error
      raise DataError.new("failed to parse delimited input: #{ex.message}", cause: ex)
    end

    def parse_rows(input : String, delimiter : Char) : Array(Array(String?))
      # Crystal's CSV lexer treats NUL as end of input, silently dropping later rows.
      raise DataError.new("input contains a NUL byte") if input.includes?('\0')

      CSV.parse(without_delimiter_only_rows(input, delimiter), separator: delimiter).compact_map do |row|
        row.map { |value| value.as(String?) } unless row.empty?
      end
    end

    private def without_delimiter_only_rows(input : String, delimiter : Char) : String
      # Check the source so quoted empty cells and newlines inside quoted fields are preserved.
      reader = Char::Reader.new(input)
      bytes = input.to_slice
      filtered = nil.as(String::Builder?)
      in_quotes = false
      only_delimiters = true
      line_start = 0
      copy_start = 0

      loop do
        char = reader.current_char
        if char.in?('\r', '\n', '\0')
          if only_delimiters && reader.pos > line_start
            filtered ||= String::Builder.new
            filtered.write(bytes[copy_start...line_start])
            copy_start = reader.pos
          end
          line_start = reader.pos + 1
          only_delimiters = !in_quotes
        elsif char != delimiter || reader.error
          in_quotes = !in_quotes if char == CSV::DEFAULT_QUOTE_CHAR
          only_delimiters = false
        end
        break unless reader.has_next?

        reader.next_char
      end

      return input unless filtered

      filtered.write(bytes[copy_start..])
      filtered.to_s
    end

    def build_data(headers : Array(String)?, series : Array(Array(String?))) : Data
      if headers
        STDERR.puts "Headers contains empty string in it.".colorize(:magenta) if headers.any?(&.empty?)

        if headers.size != series.size
          comparison = headers.size > series.size ? "greater" : "less"
          raise DataError.new("the number of headers is #{comparison} than the number of data series (headers: #{headers.size}, series: #{series.size})")
        end
      end

      Data.new(headers, series)
    end

    # Transpose arrays of (possibly) different sizes
    private def transpose2(arr : Array(Array(String?))) : Array(Array(String?))
      max_len = arr.max_of?(&.size) || 0
      Array(Array(String?)).new(max_len) do |i|
        arr.map { |row| row[i]? }
      end
    end

    private def get_headers(rows : Array(Array(String?)), headers : Bool?, transpose : Bool) : Array(String)?
      return unless headers

      if transpose
        # first element of each row becomes a header
        rows.map { |row| row[0]? || "" }
      else
        rows[0].map { |v| v || "" }
      end
    end

    private def get_series(rows : Array(Array(String?)), headers : Bool?, transpose : Bool) : Array(Array(String?))
      unless headers
        return rows if transpose
        return transpose2(rows)
      end

      # headers present but no data rows
      return Array(Array(String?)).new(rows[0].size) { [] of String? } if rows.size == 1 && !transpose

      if transpose
        rows.map { |row| row[1..] }
      else
        transpose2(rows[1..])
      end
    end
  end
end
