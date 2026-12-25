require "test_helper"

class LedgerChangesControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in @admin = users(:family_admin)
    @member = users(:family_member)
    @family = @admin.family
  end

  test "lists changes with their values" do
    entry = create_transaction(account: accounts(:depository), name: "Office rent", amount: 100)
    entry.update!(amount: 125)

    get change_history_url

    assert_response :success
    assert_select "li", text: /Office rent/
    assert_select "li", text: /-\$100\.00 → -\$125\.00/
  end

  test "filters to changes made after close" do
    @family.update!(books_closed_on: 1.month.ago.to_date)
    create_transaction(account: accounts(:depository).reload, name: "Late entry", date: 2.months.ago.to_date)
    create_transaction(account: accounts(:depository), name: "Current entry")

    get change_history_url(filter: "after_close")

    assert_select "li", text: /Late entry/
    assert_select "li", text: /Current entry/, count: 0
  end

  test "shows only changes in accounts the user can access" do
    create_transaction(account: accounts(:depository), name: "Shared account entry")
    create_transaction(account: accounts(:investment), name: "Private account entry")

    sign_in @member
    get change_history_url

    assert_select "li", text: /Shared account entry/
    assert_select "li", text: /Private account entry/, count: 0
  end

  test "never shows another family's changes" do
    create_transaction(account: accounts(:depository), name: "Dylan entry")

    sign_in users(:empty)
    get change_history_url

    assert_response :success
    assert_select "li", text: /Dylan entry/, count: 0
  end

  test "admin closes and reopens the books" do
    patch change_history_url, params: { family: { books_closed_on: "2026-06-30" } }

    assert_redirected_to change_history_url
    assert_equal Date.new(2026, 6, 30), @family.reload.books_closed_on

    patch change_history_url, params: { family: { books_closed_on: "" } }

    assert_nil @family.reload.books_closed_on
  end

  test "refuses a closing date that is not text" do
    @family.update!(books_closed_on: Date.new(2026, 6, 30))

    [ nil, true, 5 ].each do |value|
      patch change_history_url, params: { family: { books_closed_on: value } }, as: :json

      assert_equal I18n.t("ledger_changes.update.invalid_date"), flash[:alert]
      assert_equal Date.new(2026, 6, 30), @family.reload.books_closed_on
    end
  end

  test "rejects a future or unreadable closing date without reopening the books" do
    @family.update!(books_closed_on: Date.new(2026, 6, 30))

    [ (Date.current + 1).iso8601, "not a date", "   " ].each do |value|
      patch change_history_url, params: { family: { books_closed_on: value } }

      assert_equal I18n.t("ledger_changes.update.invalid_date"), flash[:alert]
      assert_equal Date.new(2026, 6, 30), @family.reload.books_closed_on
    end
  end

  test "reports another validation failure as itself, not as a bad date" do
    @family.update_columns(locale: "xx")

    patch change_history_url, params: { family: { books_closed_on: "2026-06-30" } }

    assert_not_equal I18n.t("ledger_changes.update.invalid_date"), flash[:alert]
    assert flash[:alert].present?
    assert_nil @family.reload.books_closed_on
  end

  test "shows the old amount of an entry without a currency in the account's currency" do
    entry = create_transaction(account: accounts(:depository), name: "Legacy", amount: 100)
    entry.update_columns(currency: nil)

    patch transaction_url(entry), params: { entry: { amount: 125, currency: "EUR", nature: "outflow" } }
    get change_history_url

    assert_select "p", text: /Amount: -\$100\.00 → -€125\.00/
  end

  test "renders for every role, showing only accounts the person can open" do
    entry = create_transaction(account: accounts(:depository), name: "Shared entry")
    entry.update!(amount: 55)

    [ @admin, @member ].each do |user|
      sign_in user
      get change_history_url

      assert_response :success
      assert_select "li", text: /Shared entry/
    end

    sign_in users(:intro_user)
    get change_history_url

    assert_response :success
    assert_select "li", text: /Shared entry/, count: 0
  end

  test "renders every kind of change" do
    category = categories(:food_and_drink)
    merchant = merchants(:netflix)
    entry = create_transaction(account: accounts(:depository), name: "Lunch", amount: 100, date: Date.new(2026, 6, 30))

    patch transaction_url(entry), params: { entry: { date: "2026-07-15", name: "Team lunch", currency: "EUR", excluded: "1" } }
    patch transaction_url(entry), params: { entry: { entryable_type: "Transaction", entryable_attributes: { id: entry.entryable_id, category_id: category.id, merchant_id: merchant.id, kind: "one_time" } } }
    Current.set(session: @admin.sessions.create!) { entry.reload.update!(account: accounts(:credit_card)) }

    recorded = LedgerChange.where(entry_id: entry.id).flat_map { _1.field_changes.keys }.uniq
    assert_empty %w[date name currency excluded category merchant kind account] - recorded

    get change_history_url

    assert_response :success
    [ "June 30, 2026 → July 15, 2026", "Lunch → Team lunch", "USD → EUR", "no → yes", category.name, merchant.name, "One time", accounts(:credit_card).name ].each do |text|
      assert_select "p", text: /#{Regexp.escape(text)}/
    end
  end

  test "a null closing date does not reopen the books" do
    @family.update!(books_closed_on: Date.new(2026, 6, 30))

    patch change_history_url, params: { family: { books_closed_on: nil } }, as: :json

    assert_equal I18n.t("ledger_changes.update.invalid_date"), flash[:alert]
    assert_equal Date.new(2026, 6, 30), @family.reload.books_closed_on
  end

  test "member cannot change the closing date" do
    sign_in @member

    patch change_history_url, params: { family: { books_closed_on: "2026-06-30" } }

    assert_nil @family.reload.books_closed_on
  end
end
