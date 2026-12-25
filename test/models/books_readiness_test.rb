require "test_helper"

class BooksReadinessTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @user = users(:family_admin)
    @checking = accounts(:depository)
    @card = accounts(:credit_card)
    @day = Date.new(2020, 3, 14)
  end

  test "is ready when the period is categorized, posted and in the family currency" do
    create_transaction(account: @checking, name: "Pizza", amount: 20, date: @day, category: categories(:food_and_drink))

    assert readiness.ready?
    assert_equal [ 0, 0, 0, 0 ], readiness.checks.map(&:count)
  end

  test "counts uncategorized transactions in the period only" do
    create_transaction(account: @checking, name: "Mystery", amount: 5, date: @day)
    create_transaction(account: @card, name: "Refund", amount: -5, date: @day)
    create_transaction(account: @checking, name: "Before", amount: 5, date: @day - 40)
    create_transaction(account: @checking, name: "Excluded", amount: 5, date: @day, excluded: true)

    assert_equal 2, count(:uncategorized)
    assert_not readiness.ready?
  end

  test "counts the parts of a split, not its parent" do
    entry = create_transaction(account: @checking, name: "Big shop", amount: 100, date: @day, category: categories(:food_and_drink))
    entry.split!([
      { name: "Groceries", amount: 60, category_id: categories(:food_and_drink).id },
      { name: "Household", amount: 40, category_id: nil }
    ])

    assert_equal 1, count(:uncategorized)
  end

  test "counts pending transactions separately from uncategorized ones" do
    create_transaction(account: @checking, name: "Hold", amount: 9, date: @day, category: categories(:food_and_drink)).transaction
      .update!(extra: { "plaid" => { "pending" => true } })

    assert_equal 1, count(:pending)
    assert_equal 0, count(:uncategorized)
  end

  test "counts transactions in another currency" do
    create_transaction(account: @checking, name: "Foreign", amount: 4, date: @day, currency: "EUR", category: categories(:food_and_drink))

    assert_equal 1, count(:foreign_currency)
  end

  test "counts a pending transfer match in each period one of its legs falls in" do
    out = create_transaction(account: @checking, name: "Move", amount: 50, date: @day, category: categories(:food_and_drink))
    inflow = create_transaction(account: @card, name: "Payment", amount: -50, date: @day + 3, category: categories(:food_and_drink))
    Transfer.create!(outflow_transaction: out.entryable, inflow_transaction: inflow.entryable, status: "pending", amount: 50)

    assert_equal 1, count(:unconfirmed_transfers)
    assert_equal 1, count(:unconfirmed_transfers, start_date: @day + 1, end_date: @day + 10)
    assert_equal 0, count(:unconfirmed_transfers, start_date: @day + 4, end_date: @day + 10)
  end

  test "keeps an early start date and drops one no calendar uses" do
    today = Date.current

    assert_equal Date.new(1890, 1, 1), BooksReadiness.period_from(start_date: "1890-01-01")[:start_date]
    assert_equal today.beginning_of_year, BooksReadiness.period_from(start_date: "-9999-01-01")[:start_date]
    assert_nil BooksReadiness.period_from(start_date: (today + 1).iso8601)
  end

  test "does not count a confirmed transfer" do
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)

    assert_equal 0, count(:unconfirmed_transfers)
  end

  test "ignores accounts the user cannot open and accounts excluded from reports" do
    private_account = @family.accounts.create!(name: "Admin only", balance: 0, currency: "USD", accountable: Depository.new, owner: @user)
    create_transaction(account: private_account, name: "Secret", amount: 5, date: @day)
    hidden = @family.accounts.create!(name: "Hidden", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_member), exclude_from_reports: true)
    create_transaction(account: hidden, name: "Hidden spend", amount: 5, date: @day)

    assert_equal 0, BooksReadiness.new(@family, user: users(:family_member), start_date: @day - 1, end_date: @day + 1).checks.find { |c| c.key == :uncategorized }.count
  end

  test "counts a disabled account's history" do
    closed = @family.accounts.create!(name: "Closed", balance: 0, currency: "USD", accountable: Depository.new, owner: @user, status: "disabled")
    create_transaction(account: closed, name: "Old", amount: 5, date: @day)

    assert_equal 1, count(:uncategorized)
  end

  test "counts a transfer match while either leg is still in the reports" do
    left_out = @family.accounts.create!(name: "Left out", balance: 0, currency: "USD", accountable: Depository.new, owner: @user, exclude_from_reports: true)
    match = ->(from, to, **out_options) do
      out = create_transaction(account: from, name: "Move", amount: 50, date: @day, **out_options)
      inflow = create_transaction(account: to, name: "Payment", amount: -50, date: @day)
      Transfer.create!(outflow_transaction: out.entryable, inflow_transaction: inflow.entryable, status: "pending", amount: 50)
    end

    match.call(@checking, left_out)
    match.call(left_out, @checking)
    match.call(@checking, @card, excluded: true)
    match.call(left_out, left_out.dup.tap { |account| account.update!(name: "Left out too", accountable: Depository.new) })

    assert_equal 3, count(:unconfirmed_transfers)
  end

  test "does not count a transfer match into an account the member cannot open" do
    member = users(:family_member)
    own = @family.accounts.create!(name: "Own", balance: 0, currency: "USD", accountable: Depository.new, owner: member)
    private_account = @family.accounts.create!(name: "Admin only", balance: 0, currency: "USD", accountable: Depository.new, owner: @user)
    out = create_transaction(account: own, name: "Move", amount: 50, date: @day)
    inflow = create_transaction(account: private_account, name: "Payment", amount: -50, date: @day)
    Transfer.create!(outflow_transaction: out.entryable, inflow_transaction: inflow.entryable, status: "pending", amount: 50)

    assert_empty BooksReadiness.new(@family, user: member, start_date: @day, end_date: @day).unconfirmed_transfers
  end

  test "counts a shared account only for a member who keeps it in their finances" do
    member = users(:family_member)
    shared = @family.accounts.create!(name: "Shared", balance: 0, currency: "USD", accountable: Depository.new, owner: @user)
    share = shared.account_shares.find_or_initialize_by(user: member)
    share.update!(permission: "read_only", include_in_finances: true)
    create_transaction(account: shared, name: "Theirs", amount: 5, date: @day)
    uncategorized = -> { BooksReadiness.new(@family, user: member, start_date: @day, end_date: @day).checks.find { |c| c.key == :uncategorized }.count }
    assert_equal 1, uncategorized.call

    share.update!(include_in_finances: false)
    assert_equal 0, uncategorized.call
  end

  private
    def readiness(**options)
      BooksReadiness.new(@family, user: @user, start_date: @day - 1, end_date: @day + 1, **options)
    end

    def count(key, start_date: @day - 1, end_date: @day + 1)
      BooksReadiness.new(@family, user: @user, start_date: start_date, end_date: end_date).checks.find { |c| c.key == key }.count
    end
end
