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

  test "books a transfer to an account the member cannot open against a neutral clearing account" do
    member = users(:family_member)
    mine = create_account("Member Checking", owner: member)
    private_account = create_account("ZZ Secret Savings", owner: @user)
    create_transfer(from_account: mine, to_account: private_account, amount: 15, date: @day)

    rows = parse(IifExport.new(@family, user: member, start_date: @day - 1, end_date: @day + 1).to_iif)
    named = rows.select { |r| %w[ACCNT TRNS SPL].include?(r.first) }.map { |r| r[1..3] }.flatten

    assert_not_includes named, "ZZ Secret Savings"
    assert_includes rows, [ "SPL", "GENERAL JOURNAL", "03/14/2020", "Transfers", "", "15.00", "Transfer to ZZ Secret Savings" ]
    assert_includes rows, [ "ACCNT", "Transfers", "OCASSET" ]
  end

  test "treats a pending transfer suggestion as ordinary transactions" do
    out = create_transaction(account: @checking, name: "Groceries", amount: 50, date: @day, category: categories(:food_and_drink))
    inflow = create_transaction(account: @card, name: "Unrelated refund", amount: -50, date: @day)
    Transfer.create!(outflow_transaction: out.entryable, inflow_transaction: inflow.entryable, status: "pending", amount: 50)

    rows = export_rows
    trns = rows.select { |r| r.first == "TRNS" }

    assert_equal 2, trns.size
    assert_includes rows, [ "SPL", "CHECK", "03/14/2020", "Food & Drink", "", "50.00", "Groceries" ]
  end

  test "books a transfer whose legs fall in different exports exactly once" do
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)
    Entry.where(account: @card, name: "Transfer from Checking Account").update_all(date: @day + 5)

    first = parse(IifExport.new(@family, user: @user, start_date: @day - 1, end_date: @day + 1).to_iif)
    second = parse(IifExport.new(@family, user: @user, start_date: @day + 4, end_date: @day + 6).to_iif)

    assert_equal 1, first.count { |r| r.first == "TRNS" }
    assert_equal 0, second.count { |r| r.first == "TRNS" }
  end

  test "keeps a category that shares an account's name apart from the account" do
    savings = create_account("Savings")
    category = @family.categories.create!(name: "Savings")
    create_transaction(account: savings, name: "Deposit", amount: -10, date: @day)
    create_transaction(account: @checking, name: "Set aside", amount: 7, date: @day, category: category)

    rows = export_rows

    assert_includes rows, [ "ACCNT", "Savings", "BANK" ]
    assert_includes rows, [ "ACCNT", "Savings (Category)", "EXP" ]
    assert_includes rows, [ "SPL", "CHECK", "03/14/2020", "Savings (Category)", "", "7.00", "Set aside" ]
  end

  test "gives accounts with the same name different QuickBooks names" do
    other = create_account("Checking Account")
    create_transaction(account: other, name: "Second", amount: 3, date: @day)
    create_transaction(account: @checking, name: "First", amount: 4, date: @day)

    names = parse(build_export.to_iif).select { |r| r.first == "TRNS" }.map { |r| r[3] }

    assert_equal 2, names.uniq.size
    assert_includes names, "Checking Account"
    assert_equal 1, names.count { |name| name.start_with?("Checking Account (") }
  end

  test "never lets an account take a name the export reserves for its own accounts" do
    synthetic = create_account("Uncategorized Expense")
    clearing = create_account("Transfers")
    create_transaction(account: synthetic, name: "Dep", amount: -5, date: @day)
    create_transaction(account: @checking, name: "Mystery", amount: 10, date: @day)
    create_transfer(from_account: clearing, to_account: create_account("Elsewhere", owner: users(:family_member)), amount: 3, date: @day)

    rows = export_rows
    accounts = rows.select { |r| r.first == "ACCNT" }.map { |r| r[1] }

    assert_equal accounts.map(&:downcase).uniq.size, accounts.size
    assert_includes rows, [ "ACCNT", "Uncategorized Expense", "EXP" ]
    assert_equal "BANK", rows.find { |r| r.first == "ACCNT" && r[1].start_with?("Uncategorized Expense (") }.last
  end

  test "resolves a suffix that another account already uses" do
    first = create_account("Savings")
    second = create_account("Savings")
    third = create_account("Savings (#{second.id.first(6)})")
    [ first, second, third ].each_with_index { |account, i| create_transaction(account: account, name: "t#{i}", amount: 1, date: @day) }

    names = parse(build_export.to_iif).select { |r| r.first == "TRNS" }.map { |r| r[3] }

    assert_equal 3, names.uniq.size
    assert_equal 3, names.map(&:downcase).uniq.size
  end

  test "keeps an existing name when a later duplicate is added" do
    @family.categories.create!(name: "Twin")
    create_transaction(account: @checking, name: "a", amount: 1, date: @day, category: @family.categories.find_by!(name: "Twin"))
    before = parse(build_export.to_iif).find { |r| r.first == "SPL" }[3]

    @family.categories.create!(name: "twin")
    after = parse(build_export.to_iif).find { |r| r.first == "SPL" }[3]

    assert_equal before, after
  end

  test "keeps a category's name when a newer account takes the same name" do
    category = @family.categories.create!(name: "Groceries")
    create_transaction(account: @checking, name: "Shop", amount: 5, date: @day, category: category)
    before = export_rows.find { |r| r.first == "SPL" }[3]

    create_account("Groceries")
    after = export_rows.find { |r| r.first == "SPL" }[3]

    assert_equal "Groceries", before
    assert_equal before, after
  end

  test "still books a transfer when its outflow leg rounds to zero cents" do
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)
    Entry.where(account: @checking, name: "Transfer to Credit Card").update_all(amount: 0)

    trns = export_rows.select { |r| r.first == "TRNS" }

    assert_equal 1, trns.size
    assert_equal "Credit Card", trns.first[3]
  end

  test "types a sub-account like its expense parent" do
    create_transaction(account: @checking, name: "Lunch", amount: 9, date: @day, category: categories(:food_and_drink))
    create_transaction(account: @checking, name: "Refund", amount: -4, date: @day, category: categories(:subcategory))

    rows = export_rows

    assert_includes rows, [ "ACCNT", "Food & Drink", "EXP" ]
    assert_includes rows, [ "ACCNT", "Food & Drink:Restaurants", "EXP" ]
  end

  test "books a transfer from its outflow leg even when an entry amount was edited" do
    create_transfer(from_account: @checking, to_account: @card, amount: 20, date: @day)
    Entry.where(account: @checking, name: "Transfer to Credit Card").update_all(amount: -10)

    assert_equal 1, export_rows.count { |r| r.first == "TRNS" }
  end

  test "skips accounts that are pending deletion or excluded from reports" do
    pending_deletion = create_account("Going away")
    excluded = create_account("Off the books", exclude_from_reports: true)
    pending_deletion.update_columns(status: "pending_deletion")
    create_transaction(account: pending_deletion, name: "Gone", amount: 5, date: @day)
    create_transaction(account: excluded, name: "Hidden", amount: 5, date: @day)

    assert_empty export_rows.select { |r| r.first == "TRNS" }
  end

  test "names categories whose name is blank after cleaning and keeps merged names apart" do
    bang = @family.categories.create!(name: "!")
    twin_a = @family.categories.create!(name: "Twin")
    twin_b = @family.categories.create!(name: "twin")
    create_transaction(account: @checking, name: "one", amount: 1, date: @day, category: bang)
    create_transaction(account: @checking, name: "two", amount: 2, date: @day, category: twin_a)
    create_transaction(account: @checking, name: "three", amount: 3, date: @day, category: twin_b)

    splits = parse(build_export.to_iif).select { |r| r.first == "SPL" }.map { |r| r[3] }

    assert splits.all?(&:present?)
    assert_includes splits, "Unnamed"
    assert_equal 3, splits.uniq.size
  end

  test "types a parent and all its children as expenses when any child is an expense" do
    parent = @family.categories.create!(name: "Mixed")
    income = @family.categories.create!(name: "Refunds", parent: parent)
    cost = @family.categories.create!(name: "Costs", parent: parent)
    create_transaction(account: @checking, name: "in", amount: -5, date: @day, category: income)
    create_transaction(account: @checking, name: "out", amount: 5, date: @day, category: cost)

    rows = export_rows

    assert_includes rows, [ "ACCNT", "Mixed", "EXP" ]
    assert_includes rows, [ "ACCNT", "Mixed:Refunds", "EXP" ]
    assert_includes rows, [ "ACCNT", "Mixed:Costs", "EXP" ]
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
    def create_account(name, owner: @user, **attributes)
      @family.accounts.create!(name: name, balance: 0, currency: "USD", accountable: Depository.new, owner: owner, **attributes)
    end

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
