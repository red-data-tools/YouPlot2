require "./spec_helper"

describe "plot text from input" do
  it "replaces controls and invalid bytes only in the displayed bar labels and title" do
    input = "category,Price €\a\nCafé\e\u009B,1\n🌍\x85,2\n"
    file = File.tempfile("youplot2-pass", ".csv")
    file.close
    begin
      plot = render_plot("bar", input, "--pass", file.path)
      plot.should contain("Price €.")
      plot.should contain("Café..")
      plot.should contain("🌍.")
      File.read(file.path).should eq(input)
    ensure
      file.delete
    end
  end

  it "counts distinct categories before replacing control characters and invalid bytes" do
    plot = render_plot("count", "item\nA1\a\nA1\a\nA1.\nA1\x85\n")
    plot.scan(/A1\./).size.should eq(3)
    plot.should contain(" 2 ")
  end

  it "replaces controls in xyy and xyxy series names and axis labels" do
    plot = render_plot("lines", "Year\a,Café\u007F,Tea\u009B\n1,2,3\n2,3,4\n")
    plot.should contain("Year.")
    plot.should contain("Café.")
    plot.should contain("Tea.")
    render_plot("scatter", "A\e,y\n1,2\n", "--fmt", "xyxy").should contain("A.")
    render_plot("line", "time,value\a\n1,2\n").should contain("value.")
  end

  it "keeps Unicode formatting characters in histogram titles and box labels" do
    {"hist", "box"}.each do |kind|
      render_plot(kind, "👩‍🔬\a\n1\n2\n").should contain("👩‍🔬.")
    end
  end

  it "keeps cursor controls and replaces newlines inside quoted labels in progressive mode" do
    plot = render_plot("bar", "category,value\n\"foo\nbar\",1\n", "-p")
    plot.should contain("foo.bar")
    plot.should contain("\e[?25h")
  end

  it "escapes control characters in delimiter diagnostics" do
    error = expect_raises(YouPlot2::DataError, /check the delimiter/) do
      render_plot("lines", "header\e\nfirst\a\nlast\u009B\n")
    end
    error.message.to_s.should_not match(/\p{Cc}/)
  end

  it "treats an invalid UTF-8 bar value like other non-numeric values" do
    render_plot("bar", "x,y\nA,2\x85\n").should eq(render_plot("bar", "x,y\nA,NA\n"))
  end

  it "rejects NUL bytes instead of silently truncating CSV input" do
    input = "item,value\nA,1\0\nB,2\n"
    expect_raises(YouPlot2::DataError, /NUL/) { render_plot("bar", input) }
    expect_raises(YouPlot2::DataError, /NUL/) { render_plot("bar", input, "-p") }
  end
end
