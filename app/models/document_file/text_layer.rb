# The text of each page of a PDF, in order. Callers decide how to join the
# pages and how to handle a PDF the reader cannot open; errors propagate.
#
# The reader can return smaller raised or lowered text as Unicode superscripts
# and subscripts, which hides a date, an ordinal or a CR marker from whoever
# reads the text, so text comes back as the characters drawn. The exception is a
# small number that would read as part of what it sits beside ("²3,119.01" as
# 23,119.01): it comes back as script digits, which the statement parser drops.
module DocumentFile::TextLayer
  SUPERSCRIPT_DIGITS = "⁰¹²³⁴⁵⁶⁷⁸⁹⁽⁾"
  SUBSCRIPT_DIGITS = "₀₁₂₃₄₅₆₇₈₉₍₎"
  MARKS = /[⁰¹²³⁴⁵⁶⁷⁸⁹₀₁₂₃₄₅₆₇₈₉ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ⁼⁽⁾₌₍₎]+/

  # A footnote number is drawn smaller than the text it belongs to, and this far
  # off its baseline as a fraction of that text's font size.
  OFF_BASELINE = 0.1
  # On the same baseline, a number beside an amount has to be at least this much
  # smaller to count as set apart from it.
  SMALLER = 0.95
  # The search for footnotes is skipped on a page with far more runs than a
  # statement has.
  MAX_FOOTNOTE_RUNS = 5_000
  # An amount whose first group has three digits, which a number before it
  # would read as thousands of.
  AMOUNT_AFTER_THOUSANDS = /\A\s*\d{3}(?:[.,'\u00A0\u202F ]\d{3})*[.,]\d{2}(?!\d)/

  def self.pages(content, max_pages: nil)
    pages = PDF::Reader.new(StringIO.new(content.to_s)).pages
    pages = pages.first(max_pages) if max_pages
    pages.map { |page| layout(page) }
  end

  # The text of the last page, or nil when the PDF has no more than `after`
  # pages. Only that page is read.
  def self.last_page(content, after: 0)
    pages = PDF::Reader.new(StringIO.new(content.to_s)).pages
    layout(pages.last) if pages.size > after
  end

  # Page#text, with footnote numbers marked. The page is read once.
  def self.layout(page)
    runs = page.runs
    return page.text(unicode_scripts: false) if runs.empty?

    mediabox = page.rectangles[:MediaBox] || PDF::Reader::Rectangle.new(0, 0, 0, 0)
    PDF::Reader::PageLayout.new(mark_footnotes(runs), mediabox, unicode_scripts: false).to_s
  end

  def self.mark_footnotes(runs)
    return runs if runs.size > MAX_FOOTNOTE_RUNS

    by_baseline = runs.sort_by(&:y)
    tallest = runs.map(&:font_size).max
    runs.map { |run| footnote(run, by_baseline, tallest) || run }
  end

  # The run as script digits on the line it annotates, or nil when it is not a
  # number that has to be kept apart from the text beside it.
  def self.footnote(run, by_baseline, tallest)
    mark = run.text.strip
    return unless mark.match?(/\A\(?\d{1,3}\)?\z/)

    beside = neighbours(run, by_baseline, tallest)
    host = beside.find { |other| splits_amount?(run, other) || trails_amount?(run, other) }
    if !host && mark.match?(/\A\(?\d{1,2}\)?\z/) && beside.none? { |other| completes?(run, other) }
      host = beside.find { |other| run.font_size < other.font_size && off_baseline?(run, other) }
    end
    return unless host

    script = run.y > host.y ? SUPERSCRIPT_DIGITS : SUBSCRIPT_DIGITS
    PDF::Reader::TextRun.new(run.x, host.y, run.width, run.font_size, mark.tr("0123456789()", script), run.rendering_mode)
  end

  # The runs level with this one and less than their font size away.
  def self.neighbours(run, by_baseline, tallest)
    first = by_baseline.bsearch_index { |other| other.y > run.y - tallest } || by_baseline.size
    by_baseline[first..].take_while { |other| other.y < run.endy }.select do |other|
      !other.equal?(run) && run.y < other.endy &&
        [ other.x - run.endx, run.x - other.endx ].max < other.font_size
    end
  end

  def self.off_baseline?(run, other)
    (run.y - other.y).abs >= other.font_size * OFF_BASELINE
  end

  # "3" drawn apart from "450.00" must not read as 3 450.00.
  def self.splits_amount?(run, other)
    other.x > run.x && other.text.match?(AMOUNT_AFTER_THOUSANDS) &&
      (run.font_size < other.font_size * SMALLER || off_baseline?(run, other))
  end

  # "¹" set after "450.00" on its baseline must not read as 450.001.
  def self.trails_amount?(run, other)
    other.x < run.x && run.x - other.endx < run.font_size / 2 && other.text.match?(/[.,]\d{2}\s*\z/) &&
      run.font_size < other.font_size * SMALLER
  end

  # Whether the text beside the digits makes them part of a date or of a number:
  # a day or a year next to a month name, or cents after a decimal point.
  def self.completes?(run, other)
    if other.x < run.x
      other.text.match?(/\d[.,\/-]\s*\z/) || month?(other.text[/([[:alpha:]]+)\.?\s*\z/, 1])
    else
      other.text.match?(/\A\s*[.\/-]\d/) || month?(other.text[/\A\s*([[:alpha:]]+)/, 1])
    end
  end

  def self.month?(word)
    return false unless word

    token = word.downcase
    AccountStatement::TextMetadataParser::MONTHS.key?(token) || AccountStatement::TextMetadataParser::FULL_MONTHS.key?(token)
  end
  private_class_method :layout, :mark_footnotes, :footnote, :neighbours, :off_baseline?, :splits_amount?, :trails_amount?, :completes?, :month?
end
