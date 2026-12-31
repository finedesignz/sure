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
      "Date", Depository.display_name, "Total assets", CreditCard.display_name,
      "Total liabilities", "Net worth", "Change from previous row"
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

  test "sub-cent balances are rounded once and every row foots to the cent" do
    @family.accounts.each { |account| account.balances.destroy_all }
    date = Date.new(2026, 1, 31)
    period = Period.custom(start_date: date, end_date: date)

    create_balance(account: accounts(:depository), date: date, balance: 100.004)
    create_balance(account: accounts(:other_asset), date: date, balance: 0.125)
    create_balance(account: accounts(:other_liability), date: date, balance: 0.125)
    create_balance(account: accounts(:credit_card), date: date, balance: 50.004)

    export = BalanceSheetExport.new(@family, user: @user, period: period)
    [ CSV.parse(export.to_csv, headers: true).first, xlsx_row(export) ].each do |row|
      cells = row.to_h.values.drop(1).map { |value| BigDecimal(value.to_s) }
      assert_equal %w[100.00 0.13 100.13 50.00 0.13 50.13 50.00 0.00].map { |v| BigDecimal(v) }, cells
    end
  end

  test "very large balances keep every cent in the CSV" do
    @family.accounts.each { |account| account.balances.destroy_all }
    date = Date.new(2026, 1, 31)
    create_balance(account: accounts(:depository), date: date, balance: BigDecimal("100000000000000.01"))
    create_balance(account: accounts(:credit_card), date: date, balance: BigDecimal("0.01"))

    row = CSV.parse(BalanceSheetExport.new(@family, user: @user, period: Period.custom(start_date: date, end_date: date)).to_csv, headers: true).first

    assert_equal "100000000000000.01", row["Total assets"]
    assert_equal "100000000000000.00", row["Net worth"]
  end

  test "amounts that round to zero print without a minus sign" do
    export = BalanceSheetExport.new(@family, user: @user, period: @period)
    sheet = BalanceSheetExport::Xlsx.new(sheet_name: "S", header: %w[Date A], rows: [ [ @period.start_date, BigDecimal("-0.001") ] ])
    assert_includes sheet.send(:sheet_xml), "<v>0.0</v>"

    assert_equal "0.00", export.send(:fixed_point, BigDecimal("-0.001"))
    assert_equal "-12.50", export.send(:fixed_point, BigDecimal("-12.5"))
  end

  test "the range is bounded so a request cannot ask for centuries of months" do
    export = BalanceSheetExport.new(
      @family, user: @user,
      period: Period.custom(start_date: Date.new(1900, 1, 1), end_date: Date.new(9999, 12, 31))
    )

    assert_equal Date.new(9899, 12, 31)..Date.new(9999, 12, 31), export.period.date_range
  end

  test "any range the chart can sensibly show is exported as shown" do
    [ [ Date.new(1960, 1, 1), Date.current ], [ Date.current + 3.years, Date.current + 4.years ] ].each do |first, last|
      period = Period.custom(start_date: first, end_date: last)

      assert_equal period.date_range, BalanceSheetExport.new(@family, user: @user, period: period).period.date_range
    end
  end

  test "a range long before any books is moved to dates a spreadsheet can hold" do
    export = BalanceSheetExport.new(@family, user: @user, period: Period.custom(start_date: Date.new(-9999, 1, 1), end_date: Date.new(-9999, 2, 1)))

    assert_equal [ Date.new(1900, 3, 1) ] * 2, [ export.period.start_date, export.period.end_date ]
    assert_nothing_raised { export.to_csv }
  end

  test "the last row can be part of a month, at the end date" do
    export = BalanceSheetExport.new(@family, user: @user, period: Period.custom(start_date: Date.new(2026, 1, 1), end_date: Date.new(2026, 3, 31)))

    assert_equal %w[2026-01-01 2026-02-01 2026-03-01 2026-03-31], CSV.parse(export.to_csv).drop(1).map(&:first)
  end

  test "a currency with a thousandth unit keeps it in both formats" do
    @family.update!(currency: "KWD")
    accounts(:depository).update!(currency: "KWD")
    accounts(:depository).balances.destroy_all
    create_balance(account: accounts(:depository), date: @period.start_date, balance: 1.235)
    export = BalanceSheetExport.new(@family, user: @user, period: @period)

    assert_equal "1.235", CSV.parse(export.to_csv)[1][1]
    Zip::File.open_buffer(StringIO.new(export.to_xlsx)) do |zip|
      assert_includes zip.read("xl/worksheets/sheet1.xml"), "<v>1.235</v>"
      assert_includes zip.read("xl/styles.xml"), 'formatCode="#,##0.000"'
    end
  end

  test "a currency without a smaller unit is written whole in both formats" do
    @family.update!(currency: "JPY")
    accounts(:depository).update!(currency: "JPY")
    accounts(:depository).balances.destroy_all
    create_balance(account: accounts(:depository), date: @period.start_date, balance: 1235.4)
    export = BalanceSheetExport.new(@family, user: @user, period: @period)

    assert_equal "1235", CSV.parse(export.to_csv)[1][1]
    Zip::File.open_buffer(StringIO.new(export.to_xlsx)) do |zip|
      assert_includes zip.read("xl/worksheets/sheet1.xml"), "<v>1235.0</v>"
      assert_includes zip.read("xl/styles.xml"), 'formatCode="#,##0"'
    end
  end

  test "an in-range period is left alone" do
    assert_equal @period, @export.period
  end

  test "other families' accounts never appear in the export" do
    foreign = families(:empty).accounts.create!(name: "Elsewhere", currency: "USD", balance: 0, accountable: Crypto.new)
    create_balance(account: foreign, date: @period.end_date, balance: 999_999)

    csv = @export.to_csv

    assert_not_includes CSV.parse(csv).first, Crypto.display_name
    assert_equal "4500.00", CSV.parse(csv, headers: true).to_a.last[CSV.parse(csv).first.index("Net worth")]
  end

  test "a family without accounts exports only the totals columns" do
    export = BalanceSheetExport.new(families(:empty), user: users(:empty), period: @period)
    rows = CSV.parse(export.to_csv, headers: true)

    assert_equal [ "Date", "Total assets", "Total liabilities", "Net worth", "Change from previous row" ], rows.headers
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
    assert_equal "Date", rows.first.at_xpath("c[1]/is/t").text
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

  private
    # Reads the first data row of the XLSX back as an ordered header => value hash.
    def xlsx_row(export)
      sheet = nil
      Zip::InputStream.open(StringIO.new(export.to_xlsx)) do |zip|
        while (entry = zip.get_next_entry)
          sheet = zip.read if entry.name == "xl/worksheets/sheet1.xml"
        end
      end

      rows = Nokogiri::XML(sheet).remove_namespaces!.xpath("//row")
      header = rows.first.xpath("c").map { |cell| cell.at_xpath("is/t").text }
      values = rows[1].xpath("c").map { |cell| cell.at_xpath("v").text }
      header.zip(values).to_h
    end
end
