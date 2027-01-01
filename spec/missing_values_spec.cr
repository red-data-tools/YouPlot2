require "./spec_helper"

describe "missing plot values" do
  it "skips blank histogram cells but keeps real zeros and the existing NA conversion" do
    complete = "age,label\n0,a\n0,b\n20,c\n30,d\n"
    sparse = "age,label\n0,a\nNA,b\n20,c\n30,d\n,e\n\"\",f\n ,g\n"

    render_plot("hist", sparse).should eq(render_plot("hist", complete))
  end

  it "skips absent box values and omits all-blank series" do
    sparse = "a,b,empty\n10,11,\n20,21,\n30\n40,41,\n"
    complete = "a,10,20,30,40\nb,11,21,41\n"

    render_plot("box", sparse).should eq(render_plot("box", complete, "-T"))
  end

  it "preserves implicit line coordinates after skipping a blank value" do
    sparse = "age\n10\n\"\"\n20\n"
    complete = "row,age\n1,10\n3,20\n"

    render_plot("line", sparse, "--xlabel", "row").should eq(render_plot("line", complete, "--xlabel", "row"))
  end

  it "drops a line point when either coordinate is missing in yx format" do
    sparse = "y,x\n10,1\n,2\n14,\n20,3\n"
    complete = "y,x\n10,1\n20,3\n"

    render_plot("line", sparse, "--fmt", "yx").should eq(render_plot("line", complete, "--fmt", "yx"))
  end

  {"lines", "scatter", "density"}.each do |command|
    it "#{command} filters each series independently and skips an all-blank series" do
      sparse = "x,empty,a,b\n1,,10,\n2,,20,38\n3,,30,\n,,45,40\n"
      complete = "a,1,2,3\nay,10,20,30\nb,2\nby,38\n"

      actual = render_plot(command, sparse, "--xlabel", "x")
      expected = render_plot(command, complete, "--fmt", "xyxy", "-T", "--xlabel", "x")
      actual.should eq(expected)
    end
  end

  it "skips unmatched trailing coordinates in transposed pairs" do
    sparse = "a,1,2,3\nay,10,20\nb,1,2\nby,15,25,35\n"
    complete = "a,1,2\nay,10,20\nb,1,2\nby,15,25\n"

    render_plot("scatter", sparse, "--fmt", "xyxy", "-T").should eq(render_plot("scatter", complete, "--fmt", "xyxy", "-T"))
  end

  it "counts a valid density point once when it is the only point in its series" do
    sparse = "x,a,b\n1,10,\n2,20,38\n3,30,\n"
    output = render_plot("density", sparse, "--xlim", "0,4", "--ylim", "0,40", "-w", "20", "-h", "6")

    output.chars.count('█').should eq(4)
    output.should_not match(/[░▒▓]/)
  end

  {"hist", "box", "line", "lines", "scatter", "density"}.each do |command|
    it "#{command} reports when no values can be plotted" do
      expect_raises(YouPlot2::DataError, "there are no values to plot") do
        render_plot(command, "x,y\n , \n\"\",\"\"\n")
      end
    end
  end

  it "waits for drawable points and updates the series names in progressive mode" do
    sparse = "x,a,b\n1,,\n2,,7\n3,4,8\n"
    rendered = render_plot("scatter", sparse, "--progress", "--xlim", "0,4")
    frames = rendered.split(/\e\[\d+F/).select(&.includes?('┌')).map(&.gsub(/\e\[[0-9;?]*[A-Za-z]/, "").strip)

    frames.size.should eq(2)
    frames[0].should match(/│ b *$/m)
    frames[0].should_not match(/│ a *$/m)
    frames[1].should eq(render_plot("scatter", sparse, "--xlim", "0,4").strip)
  end

  it "reports when a progressive stream ends without a drawable point" do
    expect_raises(YouPlot2::DataError, "there are no values to plot") do
      render_plot("line", "x,y\n1,\n2, \n", "--progress")
    end
  end
end

describe "empty bar series" do
  it "reports mismatched transposed columns separately from missing data" do
    {"x\ny,2,3\n", "x,2,3\ny\n"}.each do |input|
      expect_raises(YouPlot2::DataError, /same length/) { render_plot("bar", input, "-T") }
    end
  end

  {"bar", "count"}.each do |command|
    it "reports no data for #{command} with and without progressive mode" do
      expect_raises(YouPlot2::NoDataError) { render_plot(command, "x,y\n") }
      expect_raises(YouPlot2::NoDataError) { render_plot(command, "x,y\n", "-p") }
    end
  end
end

describe "delimiter-only CSV input" do
  {"bar", "count"}.each do |command|
    it "reports no data for #{command} with and without progressive mode" do
      {",\r\n,\n,", "x,y\n,\n,"}.each do |input|
        expect_raises(YouPlot2::NoDataError) { render_plot(command, input) }
        expect_raises(YouPlot2::NoDataError) { render_plot(command, input, "-p") }
      end
    end
  end

  it "uses the configured delimiter when checking for data" do
    expect_raises(YouPlot2::NoDataError, /no data/) do
      YouPlot2::DSV.parse("|\r\n||\n|", '|', false, true)
    end
  end

  it "skips delimiter-only rows and preserves quoted fields and partially empty rows" do
    quoted_rows = "\"\",\"\"\n\"alpha\n,\nbeta\",4\n"
    clean = "label,value\n#{quoted_rows}plain,\n"
    padded = ",,\r\nlabel,value\n,,\n#{quoted_rows},\rplain,\n,,"

    data = YouPlot2::DSV.parse(padded, ',', true, false)
    data.series.should eq([["", "alpha\n,\nbeta", "plain"], ["", "4", ""]])
    render_plot("bar", padded).should eq(render_plot("bar", clean))
    render_plot("bar", padded, "-p").should eq(render_plot("bar", clean, "-p"))
  end
end
