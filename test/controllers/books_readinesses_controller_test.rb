require "test_helper"

class BooksReadinessesControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in @user
    @day = Date.new(2020, 3, 14)
  end

  test "is a preview feature" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))

    get books_readiness_url

    assert_redirected_to root_path

    get reports_url

    assert_select "a[href^=?]", books_readiness_path, count: 0
  end

  test "shows a count for each check and a link to the uncategorized rows" do
    create_transaction(account: accounts(:depository), name: "Mystery", amount: 5, date: @day)

    get books_readiness_url(start_date: @day - 1, end_date: @day + 1)

    assert_response :success
    assert_select "#books_check_uncategorized", text: /1/
    assert_select "#books_check_uncategorized a[href*='transactions']"
    assert_select "#books_check_pending", text: /0/
  end

  test "says nothing needs settling when every check is clear" do
    get books_readiness_url(start_date: @day - 1, end_date: @day + 1)

    assert_response :success
    assert_select "#books_check_uncategorized a", false
    assert_includes response.body, I18n.t("books_readinesses.show.ready_title")
  end

  test "defaults to this year and ignores dates it cannot use" do
    [ "not-a-date", "1" * 200, "-9999-01-01", "99999-01-01", [ "2020-01-01" ], { a: "1" } ].each do |bad|
      get books_readiness_url(start_date: bad)

      assert_response :success, "start_date=#{bad.inspect}"
      assert_select "input[name=start_date][value=?]", Date.current.beginning_of_year.iso8601
    end
  end

  test "each review link lists the rows its check counts" do
    left_out = accounts(:credit_card).tap { |account| account.update!(exclude_from_reports: true) }
    closed = accounts(:other_asset).tap { |account| account.update!(status: "disabled") }
    pending = { "plaid" => { "pending" => true } }
    create_transaction(account: accounts(:depository), name: "Counted plain", amount: 5, date: @day)
    create_transaction(account: closed, name: "Counted closed", amount: 5, date: @day)
    create_transaction(account: left_out, name: "Not in reports", amount: 5, date: @day)
    create_transaction(account: accounts(:depository), name: "Set aside", amount: 5, date: @day, excluded: true)
    create_transaction(account: accounts(:depository), name: "On hold", amount: 5, date: @day).transaction.update!(extra: pending)

    { uncategorized: [ "Counted plain", "Counted closed" ], pending: [ "On hold" ] }.each do |key, names|
      get books_readiness_url(start_date: @day - 1, end_date: @day + 1)
      assert_select "#books_check_#{key}", text: /#{names.size}/
      get css_select("#books_check_#{key} a").first["href"]

      assert_response :success
      shown = [ "Counted plain", "Counted closed", "Not in reports", "Set aside", "On hold" ].select { |name| response.body.include?(name) }
      assert_equal names.sort, shown.sort, key.to_s
      assert_select "#transaction-search-filters p", text: I18n.t("transactions.searches.filters.badge.books_check")
    end
  end

  test "the transfer review link lists the matches counted, and all of them on request" do
    match = ->(name, account, date, to: accounts(:investment)) do
      out = create_transaction(account: account, name: name, amount: 50, date: date)
      inflow = create_transaction(account: to, name: "In #{name}", amount: -50, date: date)
      Transfer.create!(outflow_transaction: out.entryable, inflow_transaction: inflow.entryable, status: "pending", amount: 50)
    end
    [ accounts(:credit_card), accounts(:loan) ].each { |account| account.update!(exclude_from_reports: true) }
    match.call("Counted move", accounts(:depository), @day)
    match.call("Other year move", accounts(:depository), @day - 1.year)
    match.call("Unreported move", accounts(:credit_card), @day, to: accounts(:loan))

    get books_readiness_url(start_date: @day - 1, end_date: @day + 1)
    assert_select "#books_check_unconfirmed_transfers", text: /1/
    get css_select("#books_check_unconfirmed_transfers a").first["href"]
    assert_equal [ "Counted move" ], [ "Counted move", "Other year move", "Unreported move" ].select { |name| response.body.include?(name) }

    filtered = request.url
    patch bulk_update_auto_matches_url, params: { status: "confirmed" }, headers: { "Referer" => filtered }
    assert_redirected_to filtered

    get auto_matches_url
    assert_equal 3, [ "Counted move", "Other year move", "Unreported move" ].count { |name| response.body.include?(name) }
  end

  test "a listed transfer still names an account left out of reports" do
    accounts(:credit_card).update!(exclude_from_reports: true, name: "Quiet card")
    create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 75, date: @day)

    get transactions_url(q: { books_check: 1, start_date: @day, end_date: @day })

    assert_response :success
    assert_select "span.text-secondary", text: /→\s+Quiet card/
  end

  test "reports link to the check for the period shown" do
    get reports_path(period_type: :custom, start_date: "2020-03-01", end_date: "2020-03-31")

    assert_response :success
    assert_select "a[href=?]", books_readiness_path(start_date: "2020-03-01", end_date: "2020-03-31")
  end

  test "asks a signed-out visitor to sign in" do
    reset!

    get books_readiness_url

    assert_redirected_to new_session_url
  end

  test "an end date before the start date goes back to the default period" do
    get books_readiness_url(start_date: "2020-03-14", end_date: "2020-03-01")

    assert_redirected_to books_readiness_url
  end
end
