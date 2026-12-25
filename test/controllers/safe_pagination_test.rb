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
end
