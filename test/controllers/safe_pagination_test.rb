require "test_helper"

class SafePaginationTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup { sign_in users(:family_admin) }

  BAD_PARAMS = [
    { page: "abc" }, { page: "0" }, { page: "-1" }, { page: [ "1" ] }, { page: { a: "1" } },
    { page: "9" * 30 }, { per_page: [ "1" ] }, { per_page: { a: "1" } }, { per_page: "abc" },
    { per_page: "0" }, { per_page: "-5" }, { per_page: "9" * 30 }, { page: "\u0000" }, { per_page: "\u0000" }
  ].freeze

  test "a hand-edited page number or page size does not break a paginated page" do
    paths = {
      transactions: -> { transactions_path(_1) },
      account: -> { account_path(accounts(:depository), _1) },
      imports: -> { imports_path(_1) },
      exports: -> { family_exports_path(_1) },
      merchants: -> { family_merchants_path(_1.merge(family_page: _1[:page], provider_page: _1[:page])) }
    }

    paths.each do |name, path|
      BAD_PARAMS.each do |params|
        get path.call(params)

        assert_includes [ 200, 302 ], response.status, "#{name} with #{params.inspect}"
      end
    end
  end

  test "clearing a filter drops page values that are not numbers" do
    merchant = families(:dylan_family).merchants.create!(name: "Paging Merchant")

    BAD_PARAMS.each do |params|
      query = params.merge(param_key: "search", param_value: "x", q: { search: "x" })
      [ clear_filter_transactions_path(query), clear_filter_account_path(accounts(:depository), query),
        clear_filter_merchant_path(merchant, query) ].each do |path|
        delete path

        assert_response :redirect, "#{path} with #{params.inspect}"
        follow_redirect!
        assert_response :success, "after #{path} with #{params.inspect}"
      end
    end
  end

  test "a merchant page renders with a page size that is not a number" do
    merchant = families(:dylan_family).merchants.create!(name: "Paging Merchant")

    BAD_PARAMS.each do |params|
      get merchant_path(merchant, params)

      assert_response :success, params.inspect
    end
  end

  test "the dashboard outflow amounts read correctly where the decimal mark is a comma" do
    users(:family_admin).family.update!(locale: "hu")
    create_transaction(account: accounts(:depository), amount: 2750.5, date: Date.current, category: categories(:food_and_drink))

    get root_path

    assert_response :success
    assert_select "[data-donut-chart-target=amount]" do |amounts|
      assert_no_match(/\d,\d{3},\d/, amounts.map(&:text).join(" "))
    end
  end

  test "chart dates far outside any ledger do not break the dashboard or an account" do
    account = accounts(:depository)

    [ [ "2024-01-01", "1000000-01-01" ], [ "-100000-01-01", "2024-01-01" ], [ "0001-01-01", "999999-01-01" ] ].each do |start_date, end_date|
      get account_path(account, start_date: start_date, end_date: end_date)
      assert_response :success, "account #{start_date}..#{end_date}"

      get root_path(start_date: start_date, end_date: end_date)
      assert_response :success, "dashboard #{start_date}..#{end_date}"
    end
  end

  test "clearing a filter drops a page past the last possible one and bad chart values" do
    account = accounts(:depository)

    delete clear_filter_account_path(account, param_key: "search", param_value: "x", q: { search: "x" },
                                              page: "9999999", start_date: "not-a-date", end_date: "2026-99-99",
                                              chart_view: "nonsense")

    query = Rack::Utils.parse_query(URI(response.location).query)
    assert_empty query.keys & %w[page start_date end_date chart_view]

    delete clear_filter_account_path(account, param_key: "search", param_value: "x", q: { search: "x" },
                                              start_date: "2024-01-01", end_date: "2024-02-01")

    assert_includes response.location, "start_date=2024-01-01"
    assert_includes response.location, "end_date=2024-02-01"
  end

  test "a page size of zero does not replace the remembered one" do
    get transactions_path(per_page: 30)
    get transactions_path(per_page: 0)

    assert_equal "30", users(:family_admin).sessions.order(:created_at).last.reload.prev_transaction_page_params["per_page"]
  end

  test "a hand-edited search does not break the filtered pages" do
    merchant = families(:dylan_family).merchants.create!(name: "Paging Merchant")
    nul = "\u0000"

    [ "abc", [ "a" ], { search: "a#{nul}b" }, { accounts: [ nul ] }, { search: "x", start_date: nul } ].each do |q|
      [ transactions_path(q: q), account_path(accounts(:depository), q: q), merchant_path(merchant, q: q) ].each do |path|
        get path

        assert_includes [ 200, 302 ], response.status, path
      end
    end
  end

  test "a page size on the import clean step is taken from the allowed ones" do
    import = imports(:transaction)
    import.update!(
      raw_file_str: "date,amount\n2026-01-02,1\n", date_col_label: "date", amount_col_label: "amount",
      date_format: "%Y-%m-%d", number_format: "1,234.56", amount_type_strategy: "signed_amount",
      signage_convention: "inflows_positive"
    )
    import.generate_rows_from_csv
    import.rows.first.update_columns(date: "not a date")

    BAD_PARAMS.each do |params|
      [ params, params.merge(view: "errors") ].each do |query|
        get import_clean_path(import, query)

        assert_response :success, query.inspect
      end
    end
  end

  test "an impossible date in a hand-edited search is ignored and not remembered" do
    merchant = families(:dylan_family).merchants.create!(name: "Paging Merchant")

    [ "abc", "2026-13-45", "0000-01-01" ].each do |date|
      %i[start_date end_date].each do |key|
        [ transactions_path(q: { key => date }), account_path(accounts(:depository), q: { key => date }),
          merchant_path(merchant, q: { key => date }) ].each do |path|
          get path

          assert_response :success, path
        end
      end
    end

    get transactions_path
    follow_redirect! if response.redirect?
    assert_response :success
  end

  test "clearing an account filter drops chart values that are not text" do
    delete clear_filter_account_path(accounts(:depository),
      param_key: "search", param_value: "x", q: { search: "x" },
      start_date: { a: "1" }, end_date: [ "1" ], chart_view: { a: "1" })

    assert_response :redirect
    assert_no_match(/start_date|end_date|chart_view/, response.location)
  end

  test "an unknown chart view shows the balance" do
    [ { a: "1" }, "nonsense" ].each do |chart_view|
      get account_path(accounts(:depository), chart_view: chart_view)

      assert_response :success, chart_view.inspect
    end
  end

  test "a hand-edited search does not break the list of all bills" do
    user = users(:family_admin)
    user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))

    [ "abc", [ "a" ], { search: "a\u0000" }, { search: { a: "1" } }, { status: [ "x" ], sort: { a: "1" } } ].each do |q|
      get bills_path(view: "all", q: q)

      assert_response :success, q.inspect
    end
  end

  test "clearing a filter with a page size of zero keeps the remembered one" do
    get transactions_path(per_page: 30)
    delete clear_filter_transactions_path(param_key: "search", param_value: "x", q: { search: "x" }, per_page: 0)

    assert_equal "30", users(:family_admin).sessions.order(:created_at).last.reload.prev_transaction_page_params["per_page"]
  end

  test "a hand-edited account tab or statement year does not break the page" do
    [ { tab: [ "a" ] }, { tab: { a: "1" } }, { tab: "statements", statement_year: [ "a" ] },
      { tab: "statements", statement_year: { a: "1" } } ].each do |query|
      get account_path(accounts(:depository), query)

      assert_response :success, query.inspect
    end
  end
end
