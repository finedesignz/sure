require "test_helper"

class DocumentFile::TextLayerTest < ActiveSupport::TestCase
  include PdfPageTestHelper

  setup do
    @content = file_fixture("account_statements/trade_republic_it_2026_04.pdf").binread
  end

  test "returns the text of each page" do
    pages = DocumentFile::TextLayer.pages(@content)

    assert pages.any?
    assert_match(/Trade Republic/i, pages.join("\n"))
  end

  test "stops after max_pages" do
    PDF::Reader.any_instance.stubs(:pages).returns(%w[one two three].map { |text| pdf_page(text) })

    assert_equal %w[one two], DocumentFile::TextLayer.pages(@content, max_pages: 2)
  end

  test "reads only the last page, when there are more than after pages" do
    first, second, third = mock("page 1"), mock("page 2"), mock("page 3")
    DocumentFile::PageLayout.expects(:text).with(first).never
    DocumentFile::PageLayout.expects(:text).with(second).never
    DocumentFile::PageLayout.expects(:text).with(third).once.returns("three")
    PDF::Reader.any_instance.stubs(:pages).returns([ first, second, third ])

    assert_equal "three", DocumentFile::TextLayer.last_page(@content, after: 2)
  end

  test "returns no last page when the PDF has no more than after pages" do
    second = mock("page 2")
    DocumentFile::PageLayout.expects(:text).never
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

  test "reads a page full of zero-size characters quickly" do
    zero_size = "BT /F1 0 Tf 50 50 Td (#{"a" * 20_000}) Tj ET BT /F1 12 Tf 72 700 Td (Opening balance) Tj ET"

    Timeout.timeout(20) do
      assert_equal "Opening balance", DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate(zero_size))).first.squish
    end
  end

  test "reads a page full of spaces quickly" do
    spaces = Array.new(16_000) { |index| "1 0 0 1 20 #{(100 + (index * 0.03)).round(2)} Tm ( ) Tj" }.join(" ")
    content = pdf(Zlib::Deflate.deflate("BT /F1 0.02 Tf #{spaces} ET BT /F1 12 Tf 72 700 Td (Opening balance) Tj ET"))

    Timeout.timeout(20) do
      assert_equal "Opening balance", DocumentFile::TextLayer.pages(content).first.squish
    end
  end

  # pdf-reader 2.18 turns an offset crop box another way, which here let a
  # footnote number into the amount above it.
  test "crops a turned page as pdf-reader 2.15 did" do
    operations = [
      [ 12, 280, 200, "Opening balance 1,000.00" ], [ 12, 300, 200, "Closing balance" ],
      [ 12, 300, 305, "1,234.56" ], [ 7, 304, 299, "1" ]
    ].map { |size, x, y, text| "BT /F1 #{size} Tf 0 1 -1 0 #{x} #{y} Tm (#{text}) Tj ET" }.join(" ")
    content = pdf(Zlib::Deflate.deflate(operations), rotate: 90, crop: [ 100, 150, 550, 750 ])

    result = AccountStatement::TextMetadataParser.parse(DocumentFile::TextLayer.pages(content).first)

    assert_equal "1234.56", result.balance_readings.dig("labels", "closing_balance", "amount")
  end

  test "turns a page only for the rotations pdf-reader 2.15 honoured" do
    stream = Zlib::Deflate.deflate("BT /F1 12 Tf 72 700 Td (Opening balance 1,234.56) Tj ET")

    [ -90, 450 ].each do |degrees|
      assert_equal "Opening balance 1,234.56", DocumentFile::TextLayer.pages(pdf(stream, rotate: degrees)).first.squish
    end
  end

  test "sizes each character afresh when the font size is restored inside a text object" do
    restored = "BT /F1 10 Tf 40 700 Td (Balance ) Tj q /F1 6 Tf (1) Tj Q ( 1,234.56) Tj ET"

    assert_includes DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate(restored))).first, "1,234.56"
  end

  test "returns no text when no drawn character has a width" do
    hidden = "BT /F1 0 Tf 72 700 Td /Span << /ActualText (CLOSING BALANCE 9,999.99) >> BDC (x) Tj EMC ET"

    assert_equal [ "" ], DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate(hidden)))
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
    def pdf(stream, rotate: 0, crop: nil)
      objects = [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1>>",
        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]#{"/CropBox[#{crop.join(' ')}]" if crop}/Rotate #{rotate}/Contents 4 0 R/Resources<</Font<</F1<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>>>>>>>",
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
