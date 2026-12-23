require "test_helper"

class IifExportTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @user = users(:family_admin)
    @checking = accounts(:depository)
    @card = accounts(:credit_card)
    @day = Date.new(2020, 3, 14)
  end

  test "exports an expense as a balanced check against its category" do
    create_transaction(account: @checking, name: "Pizza night", amount: 42.5, date: @day, category: categories(:food_and_drink), merchant: merchants(:amazon))

    rows = export_rows

    assert_equal [ "TRNS", "CHECK", "03/14/2020", "Checking Account", "Amazon", "-42.50", "Pizza night" ], rows.find { |r| r.first == "TRNS" }
    assert_equal [ "SPL", "CHECK", "03/14/2020", "Food & Drink", "Amazon", "42.50", "Pizza night" ], rows.find { |r| r.first == "SPL" }
    assert_includes rows, [ "ACCNT", "Checking Account", "BANK" ]
    assert_includes rows, [ "ACCNT", "Food & Drink", "EXP" ]
  end

  test "exports income as a deposit and uncategorized rows to the uncategorized accounts" do
    create_transaction(account: @checking, name: "Payroll", amount: -1200, date: @day)
    create_transaction(account: @checking, name: "Mystery", amount: 9.99, date: @day)

    rows = export_rows

    assert_includes rows, [ "TRNS", "DEPOSIT", "03/14/2020", "Checking Account", "", "1200.00", "Payroll" ]
    assert_includes rows, [ "SPL", "DEPOSIT", "03/14/2020", "Uncategorized Income", "", "-1200.00", "Payroll" ]
    assert_includes rows, [ "SPL", "CHECK", "03/14/2020", "Uncategorized Expense", "", "9.99", "Mystery" ]
    assert_includes rows, [ "ACCNT", "Uncategorized Income", "INC" ]
    assert_includes rows, [ "ACCNT", "Uncategorized Expense", "EXP" ]
  end

  test "writes subcategories as parent:child with the parent defined first" do
    create_transaction(account: @checking, name: "Dinner", amount: 30, date: @day, category: categories(:subcategory))

    rows = export_rows
    accnt = rows.select { |r| r.first == "ACCNT" }.map { |r| r[1] }

    assert_includes rows, [ "SPL", "CHECK", "03/14/2020", "Food & Drink:Restaurants", "", "30.00", "Dinner" ]
    assert_operator accnt.index("Food & Drink"), :<, accnt.index("Food & Drink:Restaurants")
  end

  test "books card charges as credit card and card refunds as general journal" do
    create_transaction(account: @card, name: "Charge", amount: 20, date: @day)
    create_transaction(account: @card, name: "Refund", amount: -5, date: @day)

    rows = export_rows

    assert_includes rows, [ "TRNS", "CREDIT CARD", "03/14/2020", "Credit Card", "", "-20.00", "Charge" ]
    assert_includes rows, [ "TRNS", "GENERAL JOURNAL", "03/14/2020", "Credit Card", "", "5.00", "Refund" ]
    assert_includes rows, [ "ACCNT", "Credit Card", "CCARD" ]
  end

  test "books a transfer between exported accounts once, from its outflow leg" do
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)

    rows = export_rows
    trns = rows.select { |r| r.first == "TRNS" }

    assert_equal 1, trns.size
    assert_equal [ "TRNS", "GENERAL JOURNAL", "03/14/2020", "Checking Account", "", "-75.00", "Transfer to Credit Card" ], trns.first
    assert_includes rows, [ "SPL", "GENERAL JOURNAL", "03/14/2020", "Credit Card", "", "75.00", "Transfer to Credit Card" ]
  end

  test "books the inflow leg of a transfer when the other account is not exported" do
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)

    rows = export_rows(account_ids: [ @card.id ])
    trns = rows.select { |r| r.first == "TRNS" }

    assert_equal 1, trns.size
    assert_equal "Credit Card", trns.first[3]
    assert_equal "75.00", trns.first[5]
    assert_includes rows, [ "SPL", "GENERAL JOURNAL", "03/14/2020", "Checking Account", "", "-75.00", "Transfer from Checking Account" ]
  end

  test "skips excluded, pending, out of range and foreign currency entries and counts the foreign ones" do
    create_transaction(account: @checking, name: "Kept", amount: 1, date: @day)
    create_transaction(account: @checking, name: "Excluded", amount: 2, date: @day, excluded: true)
    create_transaction(account: @checking, name: "Before", amount: 3, date: @day - 40)
    create_transaction(account: @checking, name: "Foreign", amount: 4, date: @day, currency: "EUR")

    export = build_export
    memos = parse(export.to_iif).select { |r| r.first == "TRNS" }.map(&:last)

    assert_equal [ "Kept" ], memos
    assert_equal 1, export.skipped_foreign_currency_count
  end

  test "exports the parts of a split, not the split parent" do
    entry = create_transaction(account: @checking, name: "Big shop", amount: 100, date: @day)
    entry.split!([
      { name: "Groceries", amount: 60, category_id: categories(:food_and_drink).id },
      { name: "Household", amount: 40, category_id: nil }
    ])

    memos = parse(build_export.to_iif).select { |r| r.first == "TRNS" }.map(&:last)

    assert_equal [ "Groceries", "Household" ], memos.sort
  end

  test "only exports accounts the user can access" do
    other_user = users(:family_member)
    private_account = @family.accounts.create!(name: "Admin only", balance: 0, currency: "USD", accountable: Depository.new, owner: @user)
    create_transaction(account: private_account, name: "Secret", amount: 5, date: @day)

    export = IifExport.new(@family, user: other_user, start_date: @day - 1, end_date: @day + 1)

    assert_empty parse(export.to_iif).select { |r| r.first == "TRNS" }
  end

  test "strips tabs, line breaks, quotes and header markers from user text" do
    create_transaction(account: @checking, name: "!Tab\there\r\n\"quoted\"", amount: 5, date: @day)

    memo = parse(build_export.to_iif).find { |r| r.first == "TRNS" }.last

    assert_equal "Tab here 'quoted'", memo
  end

  test "uses CRLF line endings and the documented headers" do
    iif = build_export.to_iif

    assert iif.end_with?("\r\n")
    assert_equal "!ACCNT\tNAME\tACCNTTYPE", iif.lines.first.chomp
    assert_includes iif, "!TRNS\tTRNSTYPE\tDATE\tACCNT\tNAME\tAMOUNT\tMEMO\r\n"
    assert_includes iif, "!ENDTRNS\r\n"
  end

  test "every transaction balances to zero" do
    create_transaction(account: @checking, name: "A", amount: 10.01, date: @day)
    create_transaction(account: @checking, name: "B", amount: -3.5, date: @day)
    create_transfer(from_account: @checking, to_account: @card, amount: 12.34, date: @day)

    totals = Hash.new(0)
    group = nil
    parse(build_export.to_iif).each do |row|
      case row.first
      when "TRNS" then group = row[6] + row[2]; totals[group] += BigDecimal(row[5])
      when "SPL" then totals[group] += BigDecimal(row[5])
      end
    end

    assert totals.any?
    assert totals.values.all?(&:zero?)
  end

  test "filename carries the date range" do
    assert_equal "sure_quickbooks_20200313_to_20200315.iif", build_export.filename
  end

  private
    def build_export(account_ids: nil)
      IifExport.new(@family, user: @user, start_date: @day - 1, end_date: @day + 1, account_ids: account_ids)
    end

    def export_rows(**options)
      parse(build_export(**options).to_iif)
    end

    def parse(iif)
      iif.split("\r\n").map { |line| line.split("\t", -1) }
    end
end
