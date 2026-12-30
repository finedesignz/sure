require "test_helper"

class DocumentFile::TextLayerTest < ActiveSupport::TestCase
  setup do
    @content = file_fixture("account_statements/trade_republic_it_2026_04.pdf").binread
  end

  test "returns the text of each page" do
    pages = DocumentFile::TextLayer.pages(@content)

    assert pages.any?
    assert_match(/Trade Republic/i, pages.join("\n"))
  end

  test "stops after max_pages" do
    PDF::Reader.any_instance.stubs(:pages).returns(%w[one two three].map { |text| stub(walk: nil, text: text) })

    assert_equal %w[one two], DocumentFile::TextLayer.pages(@content, max_pages: 2)
  end

  test "reads only the last page, when there are more than after pages" do
    first, second, third = mock("page 1"), mock("page 2"), mock("page 3")
    third.stubs(:walk)
    first.expects(:text).never
    second.expects(:text).never
    third.expects(:text).once.returns("three")
    PDF::Reader.any_instance.stubs(:pages).returns([ first, second, third ])

    assert_equal "three", DocumentFile::TextLayer.last_page(@content, after: 2)
  end

  test "returns no last page when the PDF has no more than after pages" do
    second = mock("page 2")
    second.expects(:text).never
    PDF::Reader.any_instance.stubs(:pages).returns([ stub, second ])

    assert_nil DocumentFile::TextLayer.last_page(@content, after: 2)
  end

  test "raises for content that is not a PDF" do
    assert_raises(PDF::Reader::MalformedPDFError) { DocumentFile::TextLayer.pages("not a pdf") }
  end

  test "refuses a small PDF that unpacks to more than the reader allows" do
    stream = Zlib::Deflate.deflate("q Q " * 60_000_000)

    assert_raises(PDF::Reader::MalformedPDFError) { DocumentFile::TextLayer.pages(pdf(stream)) }
  end

  test "refuses a PDF whose object table claims billions of entries" do
    content = pdf(Zlib::Deflate.deflate("q Q ")).sub("xref\n0 5\n", "xref\n0 99999999999\n")

    Timeout.timeout(20) do
      assert_raises(PDF::Reader::MalformedPDFError) { DocumentFile::TextLayer.pages(content) }
    end
  end

  # pdf-reader 2.18's own Page#text returns "²⁵" for a raised year and puts a
  # footnote number against an amount, so these hold the older layout.
  test "lays raised and lowered text out as pdf-reader 2.15 did" do
    {
      "st 1 April 2026" => [ [ 12, 0, "1" ], [ 7, 5, "st" ], [ 12, 0, " April 2026" ] ],
      "1 Opening balance 1,234.56" => [ [ 12, 0, "Opening balance" ], [ 7, 5, "1" ], [ 12, 0, " 1,234.56" ] ],
      "cr 100.00" => [ [ 12, 0, "100.00" ], [ 7, 5, "cr" ] ]
    }.each do |expected, runs|
      content = drawn(runs)

      assert_equal expected, DocumentFile::TextLayer.pages(content).first.squish
      assert_equal expected, DocumentFile::TextLayer.last_page(content).squish
    end
  end

  test "reads a period drawn with raised days and two-digit years" do
    content = drawn([ [ 14, 0, "Period " ], [ 9, 4, "04" ], [ 14, 0, " Jun " ], [ 9, 4, "25" ], [ 14, 0, " - " ],
      [ 9, 4, "03" ], [ 14, 0, " Jul " ], [ 9, 4, "25" ] ])

    result = AccountStatement::TextMetadataParser.parse(DocumentFile::TextLayer.pages(content).first)

    assert_equal [ Date.new(2025, 6, 4), Date.new(2025, 7, 3) ], [ result.period_start_on, result.period_end_on ]
  end

  test "keeps a footnote number set apart from an amount out of that amount" do
    operations = [
      [ 40, 670.5, "Opening balance", 9, 0 ], [ 108.04, 670.5, "1", 6.3, 3.6 ], [ 111.53, 670.5, "4,192.44", 9, 0 ],
      [ 40, 652.5, "Closing balance", 9, 0 ], [ 106.03, 652.5, "2", 6.3, 3.6 ], [ 111.53, 652.5, "3,119.01", 9, 0 ]
    ].map { |x, y, text, size, rise| "BT /F1 #{size} Tf #{rise} Ts #{x} #{y} Td (#{text}) Tj ET" }.join(" ")

    text = DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate(operations))).first
    result = AccountStatement::TextMetadataParser.parse(text)

    assert_equal [ "4192.44", "3119.01" ], result.balance_readings["labels"].values_at("opening_balance", "closing_balance").pluck("amount"), text
  end

  # What pdf-reader 2.18 measures or substitutes differently from 2.15.
  test "takes characters as drawn and sized as pdf-reader 2.15 sized them" do
    replaced = "BT /F1 12 Tf 72 700 Td /Span << /ActualText (one thousand) >> BDC (1,000.00) Tj EMC ET"

    assert_equal "1,000.00", DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate(replaced))).first.squish

    tilted = "BT /F1 60 Tf 0.7071 0.7071 -0.7071 0.7071 100 300 Tm (COPY) Tj ET"
    page = PDF::Reader.new(StringIO.new(pdf(Zlib::Deflate.deflate(tilted)))).pages.first

    assert_in_delta 84.85, DocumentFile::PageCharacters.on(page).first.font_size, 0.1
  end

  test "lays out tiny text on a bounded grid" do
    content = drawn([ [ 0.001, 0, "Opening balance" ] ])

    Timeout.timeout(20) do
      text = DocumentFile::TextLayer.pages(content).first

      assert_includes text, "Opening balance"
      assert_operator text.length, :<, 11_000_000
    end
  end

  private
    # A one-page PDF of [ font size, rise, text ] runs drawn one after another.
    def drawn(runs)
      operations = runs.map { |size, rise, text| "/F1 #{size} Tf #{rise} Ts (#{text}) Tj" }.join(" ")
      pdf(Zlib::Deflate.deflate("BT 72 700 Td #{operations} ET"))
    end

    # A one-page PDF with the given compressed page content.
    def pdf(stream)
      objects = [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1>>",
        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Contents 4 0 R/Resources<</Font<</F1<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>>>>>>>",
        "<</Length #{stream.bytesize}/Filter/FlateDecode>>stream\n".b + stream + "\nendstream".b
      ]
      out = "%PDF-1.5\n".b
      offsets = objects.each_with_index.map do |object, index|
        out.bytesize.tap { out << "#{index + 1} 0 obj\n" << object << "\nendobj\n" }
      end
      table = out.bytesize
      out << "xref\n0 5\n0000000000 65535 f \n" << offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
      out << "trailer<</Size 5/Root 1 0 R>>\nstartxref\n#{table}\n%%EOF\n"
    end
end
