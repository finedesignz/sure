require "test_helper"

class AccountStatement::ActivityLookupTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @account = accounts(:depository)
    @start = Date.new(2024, 1, 1)
    @end = Date.new(2024, 1, 31)
  end

  def statement_for(account, **attrs)
    AccountStatement.create_from_upload!(
      family: @family,
      account: account,
      file: uploaded_file(filename: "#{SecureRandom.hex(4)}.csv", content_type: "text/csv", content: "date,amount\n#{SecureRandom.hex(4)},1\n")
    ).tap do |statement|
      statement.update!({ period_start_on: @start, period_end_on: @end, currency: account.currency }.merge(attrs))
    end
  end

  def movement(statement, account = @account)
    AccountStatement::ActivityLookup.new(account, [ statement ])
      .movement(statement.period_start_on, statement.period_end_on, statement.statement_currency)
  end

  test "an asset account's movement is the negated sum of its transactions in the period" do
    create_transaction(account: @account, date: @start, amount: 40)
    create_transaction(account: @account, date: @end, amount: -250)
    create_transaction(account: @account, date: @start - 1, amount: 999)
    create_transaction(account: @account, date: @end + 1, amount: 999)

    assert_equal 210, movement(statement_for(@account))
  end

  test "a liability account's movement is the sum of its transactions" do
    card = accounts(:credit_card)
    create_transaction(account: card, date: @start + 3, amount: 80)
    create_transaction(account: card, date: @start + 9, amount: -30)

    assert_equal 50, movement(statement_for(card), card)
  end

  test "no transactions is a zero movement, not an unavailable one" do
    assert_equal 0, movement(statement_for(@account))
  end

  test "a statement in another currency than the account's is unavailable when the period is empty" do
    assert_nil movement(statement_for(@account, currency: "EUR"))
  end

  test "a period that is not over yet is unavailable, not a partial sum" do
    today = Date.current
    create_transaction(account: @account, date: today, amount: 40)

    assert_nil movement(statement_for(@account, period_start_on: today + 1, period_end_on: today + 30))
    assert_nil movement(statement_for(@account, period_start_on: today, period_end_on: today + 1))
    assert_nil movement(statement_for(@account, period_start_on: today, period_end_on: today))

    yesterday = statement_for(@account, period_start_on: today - 1, period_end_on: today - 1)
    before = movement(yesterday)
    create_transaction(account: @account, date: today - 1, amount: 7)

    assert_equal before - 7, movement(yesterday)
  end

  test "valuations do not count as movement" do
    create_valuation(account: @account, date: @start + 5, amount: 9_999)
    create_transaction(account: @account, date: @start + 6, amount: 25)

    assert_equal(-25, movement(statement_for(@account)))
  end

  test "trades in a cash account count as movement" do
    security = Security.create!(ticker: "ACTV", name: "Activity test security")
    create_trade(security, account: @account, qty: 2, price: 10, date: @start + 4)
    create_transaction(account: @account, date: @start + 6, amount: 5)

    assert_equal(-25, movement(statement_for(@account)))
  end

  test "transactions in another currency make the movement unavailable" do
    create_transaction(account: @account, date: @start + 6, amount: 25, currency: "EUR")

    assert_nil movement(statement_for(@account))
  end

  test "non-cash accounts have no movement to compare" do
    property = accounts(:property)

    assert_nil movement(statement_for(property), property)
  end

  test "a range outside the statements the lookup was built for is unavailable, not zero" do
    january = statement_for(@account)
    lookup = AccountStatement::ActivityLookup.new(@account, [ january ])

    assert_nil lookup.movement(Date.new(2024, 2, 1), Date.new(2024, 2, 29), "USD")
  end

  test "one lookup serves every statement of the account" do
    february = statement_for(@account, period_start_on: Date.new(2024, 2, 1), period_end_on: Date.new(2024, 2, 29))
    january = statement_for(@account)
    create_transaction(account: @account, date: Date.new(2024, 1, 15), amount: 10)
    create_transaction(account: @account, date: Date.new(2024, 2, 15), amount: 20)

    lookup = AccountStatement::ActivityLookup.new(@account, [ january, february ])

    assert_equal(-10, lookup.movement(january.period_start_on, january.period_end_on, "USD"))
    assert_equal(-20, lookup.movement(february.period_start_on, february.period_end_on, "USD"))
  end
end
