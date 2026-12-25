# The text of each page of a PDF, in order. Callers decide how to join the
# pages and how to handle a PDF the reader cannot open; errors propagate.
module DocumentFile::TextLayer
  # The reader returns smaller text just above or below its line as Unicode
  # superscripts and subscripts: "1ˢᵗ April", or a whole date as "₀₁₋₀₄₋₂₀₂₆".
  SCRIPT_DIGITS = "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎"
  PLAIN_DIGITS = "0123456789+\\-=()" * 2
  SCRIPT_LETTERS = "ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"
  PLAIN_LETTERS = "abcdefghijklmnoprstuvwxyzaehijklmnoprstuvx"
  # Digits touching a number are a footnote mark or small cents. They stay as
  # they are, or "1,234.56¹" would read as another amount.
  SCRIPT_TEXT = /[#{SCRIPT_LETTERS}]+|(?<![\d.,#{SCRIPT_DIGITS}])[#{SCRIPT_DIGITS}]+/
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
    text.gsub(SCRIPT_TEXT) { |script| script.tr(SCRIPT_DIGITS, PLAIN_DIGITS).tr(SCRIPT_LETTERS, PLAIN_LETTERS) }
  end
  private_class_method :plain
end
