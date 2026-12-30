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
    PDF::Reader.any_instance.stubs(:pages).returns(%w[one two three].map { |text| stub(runs: [], text: text) })

    assert_equal %w[one two], DocumentFile::TextLayer.pages(@content, max_pages: 2)
  end

  test "reads only the last page, when there are more than after pages" do
    first, second, third = mock("page 1"), mock("page 2"), mock("page 3")
    third.stubs(:runs).returns([])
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

  test "returns raised and lowered text as plain characters and leaves marks and cents" do
    {
      "1st April 2026" => [ [ 12, 0, "1" ], [ 7, 5, "st" ], [ 12, 0, " April 2026" ] ],
      "Period 01-04-2026" => [ [ 14, 0, "Period " ], [ 8, -2, "01-04-2026" ] ],
      "Period 1 avril 2026" => [ [ 14, 0, "Period " ], [ 8, -2, "1 avril 2026" ] ],
      "Opening balance¹ on 1 April 2026²" => [ [ 12, 0, "Opening balance" ], [ 7, 5, "1" ], [ 12, 0, " on 1 April 2026" ], [ 7, 5, "2" ] ],
      "1,234.56¹²" => [ [ 12, 0, "1,234.56" ], [ 7, 5, "12" ] ],
      "¹1,234.56" => [ [ 7, 5, "1" ], [ 12, 0, "1,234.56" ] ],
      "-1,234.56" => [ [ 7, 5, "-" ], [ 12, 0, "1,234.56" ] ],
      "1,234⁵⁰" => [ [ 12, 0, "1,234" ], [ 7, 5, "50" ] ],
      "100.00cr" => [ [ 12, 0, "100.00" ], [ 7, 5, "cr" ] ],
      "100.00dr" => [ [ 12, 0, "100.00" ], [ 7, 5, "dr" ] ],
      "1,234.50" => [ [ 12, 0, "1,234." ], [ 7, 5, "50" ] ]
    }.each do |expected, runs|
      drawn = runs.map { |size, rise, text| "/F1 #{size} Tf #{rise} Ts (#{text}) Tj" }.join(" ")
      content = pdf(Zlib::Deflate.deflate("BT 72 700 Td #{drawn} ET"))

      assert_equal expected, DocumentFile::TextLayer.pages(content).first.squish
      assert_equal expected, DocumentFile::TextLayer.last_page(content).squish
    end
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

  test "keeps a number drawn apart from an amount out of that amount" do
    {
      "on the same baseline, smaller" => [ 6, 700, 493.0 ],
      "almost on the same baseline" => [ 6, 700.5, 491.66 ],
      "full size, off the baseline" => [ 10, 703, 492.0 ]
    }.each do |label, (size, y, x)|
      result = parse_drawn([
        [ 40, 760, "Period: 01.04.2026 - 30.04.2026", 10 ],
        [ 40, 700, "Opening balance", 10 ], [ x, y, "3", size ], [ 500, 700, "450.00", 10 ],
        [ 40, 660, "Closing balance", 10 ], [ 500, 660, "950.00", 10 ]
      ])

      assert_equal [ "450.0", "950.0" ], result.balance_readings["labels"].values_at("opening_balance", "closing_balance").pluck("amount"), label
    end
  end

  test "keeps a number set straight after an amount out of that amount" do
    result = parse_drawn([
      [ 40, 700, "Opening balance", 10 ], [ 500, 700, "450.00", 10 ], [ 530.6, 700, "1", 7 ],
      [ 40, 660, "Closing balance", 10 ], [ 500, 660, "950.00", 10 ]
    ])

    assert_equal [ "450.0", "950.0" ], result.balance_readings["labels"].values_at("opening_balance", "closing_balance").pluck("amount")
  end

  test "reads raised and lowered days and two-digit years" do
    runs = [ [ 14, 0, "Period " ], [ 9, 4, "04" ], [ 14, 0, " Jun " ], [ 9, 4, "25" ], [ 14, 0, " - " ],
      [ 9, 4, "03" ], [ 14, 0, " Jul " ], [ 9, 4, "25" ] ]
    drawn = runs.map { |size, rise, text| "/F1 #{size} Tf #{rise} Ts (#{text}) Tj" }.join(" ")
    text = DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate("BT 72 700 Td #{drawn} ET"))).first

    result = AccountStatement::TextMetadataParser.parse(text)

    assert_equal [ Date.new(2025, 6, 4), Date.new(2025, 7, 3) ], [ result&.period_start_on, result&.period_end_on ], text

    result = parse_drawn([ [ 50, 698.5, "3", 8 ], [ 60, 700, "Sep 21 - 1 Oct 21", 12 ] ])

    assert_equal [ Date.new(2021, 9, 3), Date.new(2021, 10, 1) ], [ result&.period_start_on, result&.period_end_on ]
  end

  private
    # Each run is [ x, y, text, font size ], positioned on its own.
    def parse_drawn(runs)
      operations = runs.map { |x, y, text, size| "BT /F1 #{size} Tf #{x} #{y} Td (#{text}) Tj ET" }.join(" ")
      AccountStatement::TextMetadataParser.parse(DocumentFile::TextLayer.pages(pdf(Zlib::Deflate.deflate(operations))).first)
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
