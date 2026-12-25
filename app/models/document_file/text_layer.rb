# The text of each page of a PDF, in order. Callers decide how to join the
# pages and how to handle a PDF the reader cannot open; errors propagate.
module DocumentFile::TextLayer
  # The reader returns smaller text just above or below its line as Unicode
  # superscripts and subscripts, such as "1ˢᵗ April" or a raised label. Letters
  # and signs are returned as plain characters. Digits stay as they are: a
  # footnote mark next to an amount would become part of it.
  SCRIPT_FORMS = "ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ⁺⁻₊₋"
  PLAIN_FORMS = "abcdefghijklmnoprstuvwxyzaehijklmnoprstuvx+\\-+\\-"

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

  def self.plain(text) = text.tr(SCRIPT_FORMS, PLAIN_FORMS)
  private_class_method :plain
end
