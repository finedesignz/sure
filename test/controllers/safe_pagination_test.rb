require "test_helper"

class SafePaginationTest < ActionDispatch::IntegrationTest
  setup { sign_in users(:family_admin) }

  BAD_PARAMS = [
    { page: "abc" }, { page: "0" }, { page: "-1" }, { page: [ "1" ] }, { page: { a: "1" } },
    { page: "9" * 30 }, { per_page: [ "1" ] }, { per_page: { a: "1" } }, { per_page: "abc" }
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

  test "a page size on the import clean step is taken from the allowed ones" do
    import = imports(:transaction)
    import.update!(
      raw_file_str: "date,amount\n2026-01-02,1\n", date_col_label: "date", amount_col_label: "amount",
      date_format: "%Y-%m-%d", number_format: "1,234.56", amount_type_strategy: "signed_amount",
      signage_convention: "inflows_positive"
    )
    import.generate_rows_from_csv

    BAD_PARAMS.each do |params|
      get import_clean_path(import, params)

      assert_includes [ 200, 302 ], response.status, params.inspect
    end
  end
end
