# The text of each page of a PDF, in order. Callers decide how to join the
# pages and how to handle a PDF the reader cannot open; errors propagate.
#
# The reader returns smaller text just above or below its line as Unicode
# superscripts and subscripts. Where that is text (a date, a word, an ordinal
# suffix, a sign, a CR or DR marker, cents after a decimal point) it comes back
# as plain characters. What else is raised or
# lowered is a footnote mark or small cents and stays as it is, or
# "balance¹ 234.56" would read as another amount.
module DocumentFile::TextLayer
  SUPERSCRIPT_DIGITS = "⁰¹²³⁴⁵⁶⁷⁸⁹⁽⁾"
  SUBSCRIPT_DIGITS = "₀₁₂₃₄₅₆₇₈₉₍₎"
  SCRIPT_DIGITS = "⁰¹²³⁴⁵⁶⁷⁸⁹₀₁₂₃₄₅₆₇₈₉"

  # A footnote number is drawn this much smaller than its line, and this far
  # off its baseline as a fraction of the line's font size.
  SMALLER = 0.85
  OFF_BASELINE = 0.1
  # Every small number is compared with every other run, so a page with far more
  # runs than a statement has is left as the reader lays it out.
  MAX_FOOTNOTE_RUNS = 5_000
  SCRIPT_LETTERS = "ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"
  SCRIPTS = "#{SCRIPT_DIGITS}#{SCRIPT_LETTERS}"
  PLAIN = "#{"0123456789" * 2}abcdefghijklmnoprstuvwxyzaehijklmnoprstuvx"
  MARKS = /[#{SCRIPTS}⁼⁽⁾₌₍₎]+/

  DAY = /(?:\d{1,2}|[#{SCRIPT_DIGITS}]{1,2})/
  YEAR = /[\d#{SCRIPT_DIGITS}]{4}(?![.,]?[\d#{SCRIPT_DIGITS}])/
  MONTH = /[[:alpha:]]{3,10}\.?/
  TEXT = /
    (?<=\d)(?:ˢᵗ|ⁿᵈ|ʳᵈ|ᵗʰ|ᵉʳ|ᶜʳ|ᵈʳ) |
    (?<=\d[.,])[#{SCRIPT_DIGITS}]{2}(?![#{SCRIPT_DIGITS}]) |
    (?<![[:alnum:].,#{SCRIPTS}])#{DAY}\p{Blank}+#{MONTH}\p{Blank}+#{YEAR} |
    \b#{MONTH}\p{Blank}+#{DAY},?\p{Blank}+#{YEAR} |
    (?<![\d.,#{SCRIPTS}])[#{SCRIPT_DIGITS}]{1,4}[.\/-][#{SCRIPT_DIGITS}]{1,2}[.\/-][#{SCRIPT_DIGITS}]{2,4} |
    (?<!\S)(?=[#{SCRIPTS}.,:\/-]*(?:[#{SCRIPT_LETTERS}]{2}|[#{SCRIPT_DIGITS}]{4}))[#{SCRIPTS}.,:\/-]+(?!\S)
  /x

  def self.pages(content, max_pages: nil)
    pages = PDF::Reader.new(StringIO.new(content.to_s)).pages
    pages = pages.first(max_pages) if max_pages
    pages.map { |page| plain(layout(page)) }
  end

  # The text of the last page, or nil when the PDF has no more than `after`
  # pages. Only that page is read.
  def self.last_page(content, after: 0)
    pages = PDF::Reader.new(StringIO.new(content.to_s)).pages
    plain(layout(pages.last)) if pages.size > after
  end

  # The reader only marks small raised or lowered digits as such when they touch
  # the text beside them. One set slightly apart can land on that text's row with
  # nothing between, and "²3,119.01" drawn that way would read as 23,119.01.
  def self.layout(page)
    runs = page.runs
    return page.text if runs.size > MAX_FOOTNOTE_RUNS

    marks = runs.map { |run| footnote(run, runs) }
    return page.text if marks.none?

    runs = runs.zip(marks).map { |run, mark| mark || run }
    mediabox = page.rectangles[:MediaBox] || PDF::Reader::Rectangle.new(0, 0, 0, 0)
    PDF::Reader::PageLayout.new(runs, mediabox).to_s
  end

  # The run as script digits on the line it annotates, or nil when it is not a
  # footnote number beside larger text.
  def self.footnote(run, runs)
    mark = run.text.strip
    return unless mark.match?(/\A\(?\d{1,2}\)?\z/)

    host = runs.find do |other|
      run.font_size < other.font_size * SMALLER &&
        (run.y - other.y).abs >= other.font_size * OFF_BASELINE &&
        run.y < other.endy && other.y < run.endy &&
        [ other.x - run.endx, run.x - other.endx ].max < other.font_size
    end
    return unless host

    script = run.y > host.y ? SUPERSCRIPT_DIGITS : SUBSCRIPT_DIGITS
    PDF::Reader::TextRun.new(run.x, host.y, run.width, run.font_size, mark.tr("0123456789()", script), run.rendering_mode)
  end

  def self.plain(text)
    text.tr("⁺⁻₊₋", "+\\-+\\-").gsub(TEXT) { |match| match.tr(SCRIPTS, PLAIN) }
  end
  private_class_method :layout, :footnote, :plain
end
