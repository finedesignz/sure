require "test_helper"

class BalanceSheetExportTest < ActiveSupport::TestCase
  include BalanceTestHelper

  setup do
    @family = families(:dylan_family)
    @user = users(:family_admin)
    @family.accounts.each { |account| account.balances.destroy_all }

    @period = Period.custom(start_date: Date.new(2026, 4, 15), end_date: Date.new(2026, 7, 15))

    create_balance(account: accounts(:depository), date: @period.start_date, balance: 5000)
    create_balance(account: accounts(:depository), date: @period.end_date, balance: 6000)
    create_balance(account: accounts(:credit_card), date: @period.start_date, balance: 1000)
    create_balance(account: accounts(:credit_card), date: @period.end_date, balance: 1500)

    @export = BalanceSheetExport.new(@family, user: @user, period: @period)
  end

  test "csv has one row per month with groups, totals and net worth" do
    rows = CSV.parse(@export.to_csv)

    assert_equal [
      "Month end", Depository.display_name, "Total assets", CreditCard.display_name,
      "Total liabilities", "Net worth", "Change from prior month"
    ], rows.first

    assert_equal 4, rows.size - 1
    assert_equal [ "2026-04-15", "2026-05-15", "2026-06-15", "2026-07-15" ], rows.drop(1).map(&:first)

    last = rows.last
    assert_equal [ "2026-07-15", "6000.00", "6000.00", "1500.00", "1500.00", "4500.00" ], last.first(6)
  end

  test "net worth equals assets minus liabilities on every row" do
    rows = CSV.parse(@export.to_csv, headers: true)

    rows.each do |row|
      assert_equal BigDecimal(row["Total assets"]) - BigDecimal(row["Total liabilities"]), BigDecimal(row["Net worth"])
    end
  end

  test "a family without accounts exports only the totals columns" do
    export = BalanceSheetExport.new(families(:empty), user: users(:empty), period: @period)
    rows = CSV.parse(export.to_csv, headers: true)

    assert_equal [ "Month end", "Total assets", "Total liabilities", "Net worth", "Change from prior month" ], rows.headers
    assert rows.all? { |row| row["Net worth"] == "0.00" }
  end

  test "xlsx is a workbook with a header row and numeric cells" do
    entries = {}
    Zip::InputStream.open(StringIO.new(@export.to_xlsx)) do |zip|
      while (entry = zip.get_next_entry)
        entries[entry.name] = zip.read
      end
    end

    assert_equal %w[[Content_Types].xml _rels/.rels xl/_rels/workbook.xml.rels xl/styles.xml xl/workbook.xml xl/worksheets/sheet1.xml].sort, entries.keys.sort

    entries.each_value { |xml| assert_empty Nokogiri::XML(xml) { |config| config.strict }.errors }

    sheet = Nokogiri::XML(entries.fetch("xl/worksheets/sheet1.xml")).remove_namespaces!
    rows = sheet.xpath("//row")

    assert_equal 5, rows.size
    assert_equal "Month end", rows.first.at_xpath("c[1]/is/t").text
    assert_equal "Net worth", rows.first.at_xpath("c[6]/is/t").text

    last = rows.last
    # 2026-07-15 as an Excel serial date
    assert_equal (Date.new(2026, 7, 15) - Date.new(1899, 12, 30)).to_i.to_s, last.at_xpath("c[1]/v").text
    assert_equal "4500.0", last.at_xpath("c[6]/v").text
  end

  test "xlsx escapes markup in labels" do
    xlsx = BalanceSheetExport::Xlsx.new(sheet_name: "A/B: C", header: [ "Date", "R&D <b>" ], rows: [])

    Zip::InputStream.open(StringIO.new(xlsx.to_binary)) do |zip|
      contents = {}
      while (entry = zip.get_next_entry)
        contents[entry.name] = zip.read
      end

      assert_empty Nokogiri::XML(contents["xl/worksheets/sheet1.xml"]) { |config| config.strict }.errors
      assert_includes contents["xl/worksheets/sheet1.xml"], "R&amp;D &lt;b&gt;"
      assert_includes contents["xl/workbook.xml"], 'name="A B  C"'
    end
  end

  test "filename carries the period" do
    assert_equal "balances_20260415_to_20260715.csv", @export.filename("csv")
  end
end
