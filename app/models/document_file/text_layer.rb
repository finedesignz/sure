# The text of each page of a PDF, in order. Callers decide how to join the
# pages and how to handle a PDF the reader cannot open; errors propagate.
#
# The reader returns smaller text just above or below its line as Unicode
# superscripts and subscripts. Where that is text (a date, a word, an ordinal
# suffix, a sign) it comes back as plain characters. What else is raised or
# lowered is a footnote mark or small cents and stays as it is, or
# "balance¹ 234.56" would read as another amount.
module DocumentFile::TextLayer
  SCRIPT_DIGITS = "⁰¹²³⁴⁵⁶⁷⁸⁹₀₁₂₃₄₅₆₇₈₉"
  SCRIPT_LETTERS = "ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"
  SCRIPTS = "#{SCRIPT_DIGITS}#{SCRIPT_LETTERS}"
  PLAIN = "#{"0123456789" * 2}abcdefghijklmnoprstuvwxyzaehijklmnoprstuvx"
  MARKS = /[#{SCRIPTS}⁼⁽⁾₌₍₎]+/

  DAY = /(?:\d{1,2}|[#{SCRIPT_DIGITS}]{1,2})/
  YEAR = /[\d#{SCRIPT_DIGITS}]{4}(?![.,]?[\d#{SCRIPT_DIGITS}])/
  MONTH = /[[:alpha:]]{3,10}\.?/
  TEXT = /
    (?<=\d)(?:ˢᵗ|ⁿᵈ|ʳᵈ|ᵗʰ|ᵉʳ) |
    (?<![[:alnum:].,#{SCRIPTS}])#{DAY}\p{Blank}+#{MONTH}\p{Blank}+#{YEAR} |
    \b#{MONTH}\p{Blank}+#{DAY},?\p{Blank}+#{YEAR} |
    (?<![\d.,#{SCRIPTS}])[#{SCRIPT_DIGITS}]{1,4}[.\/-][#{SCRIPT_DIGITS}]{1,2}[.\/-][#{SCRIPT_DIGITS}]{2,4} |
    (?<!\S)(?=[#{SCRIPTS}.,:\/-]*(?:[#{SCRIPT_LETTERS}]{2}|[#{SCRIPT_DIGITS}]{4}))[#{SCRIPTS}.,:\/-]+(?!\S)
  /x

  def self.pages(content, max_pages: nil)
    pages = PDF::Reader.new(StringIO.new(content.to_s)).pages
    pages = pages.first(max_pages) if max_pages
    pages.map { |page| plain(page.text) }
  end

  # The text of the last page, or nil when the PDF has no more than `after`
  # pages. Only that page is read.
  def self.last_page(content, after: 0)
    pages = PDF::Reader.new(StringIO.new(content.to_s)).pages
    plain(pages.last.text) if pages.size > after
  end

  def self.plain(text)
    text.tr("⁺⁻₊₋", "+\\-+\\-").gsub(TEXT) { |match| match.tr(SCRIPTS, PLAIN) }
  end
  private_class_method :plain
end
