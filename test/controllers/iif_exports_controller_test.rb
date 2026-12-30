require "test_helper"

class IifExportsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in users(:family_admin)
  end

  test "downloads an IIF file for the requested range" do
    create_transaction(account: accounts(:depository), name: "Coffee beans", amount: 12, date: Date.new(2020, 3, 14))

    get iif_export_path(start_date: "2020-03-01", end_date: "2020-03-31")

    assert_response :success
    assert_match "sure_quickbooks_20200301_to_20200331.iif", response.headers["Content-Disposition"]
    assert_includes response.body, "TRNS\tCHECK\t03/14/2020\tChecking Account\t\t-12.00\tCoffee beans"
    assert_equal "0", response.headers["X-Skipped-Foreign-Currency"]
  end

  test "rejects a range that ends before it starts" do
    get iif_export_path(start_date: "2020-03-31", end_date: "2020-03-01")

    assert_response :unprocessable_entity
  end

  test "ignores an unparseable date and falls back to the current year" do
    get iif_export_path(start_date: "not-a-date")

    assert_response :success
  end

  test "requires sign in" do
    reset!

    get iif_export_path

    assert_redirected_to new_session_path
  end
end
