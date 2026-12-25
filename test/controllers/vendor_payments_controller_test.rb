require "test_helper"

class VendorPaymentsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in @user = users(:family_admin)
    @family = @user.family
    @year = Date.current.year - 1
    @acme = @family.merchants.create!(name: "Acme Design")
    @entry = create_transaction(
      account: accounts(:depository), amount: 2_500, date: Date.new(@year, 3, 15),
      merchant: @acme, name: "Invoice 12"
    )
  end

  test "lists the year's vendors and marks those at the threshold" do
    get vendor_payments_path(year: @year)

    assert_response :success
    assert_select "a[href=?]", vendor_payment_path(@acme.id, year: @year), text: "Acme Design"
    assert_select "span", text: I18n.t("vendor_payments.index.meets_threshold")
    assert_select "a[href=?]", vendor_payments_path(format: :csv, year: @year)
  end

  test "a typed threshold replaces the default and follows the drill-down" do
    get vendor_payments_path(year: @year, threshold: "3000")

    assert_response :success
    assert_select "span", text: I18n.t("vendor_payments.index.meets_threshold"), count: 0
    assert_select "a[href=?]", vendor_payment_path(@acme.id, year: @year, threshold: "3000")
  end

  test "drills down to a vendor's payments" do
    get vendor_payment_path(@acme.id, year: @year)

    assert_response :success
    assert_select "a[href=?]", entry_path(@entry), text: "Invoice 12"
  end

  test "lists the payments with no merchant" do
    create_transaction(account: accounts(:depository), amount: 80, date: Date.new(@year, 4, 1), name: "Check 1001")

    get vendor_payments_path(year: @year)
    assert_select "a[href=?]", vendor_payment_path(VendorPayments::NO_VENDOR_ID, year: @year)

    get vendor_payment_path(VendorPayments::NO_VENDOR_ID, year: @year)
    assert_response :success
    assert_select "td, th", text: /Check 1001/
  end

  test "exports the report as CSV with names escaped against formulas" do
    @acme.update!(name: "=HYPERLINK(1)")

    get vendor_payments_path(format: :csv, year: @year)

    assert_response :success
    assert_equal "text/csv", response.media_type
    rows = CSV.parse(response.body, headers: true)
    assert_equal "'=HYPERLINK(1)", rows.first["Vendor"]
    assert_equal "2500.0", rows.first["Paid other ways"]
    assert_equal VendorPayments.threshold_for(@year), rows.first["Threshold"].to_i
    assert_equal "yes", rows.first["Meets threshold"]
  end

  test "exports a vendor's payments as CSV" do
    get vendor_payment_path(@acme.id, format: :csv, year: @year)

    assert_response :success
    assert_match "vendor_payments_#{@year}_acme-design.csv", response.headers["Content-Disposition"]
    row = CSV.parse(response.body, headers: true).first
    assert_equal [ "#{@year}-03-15", "Invoice 12", "Acme Design", "No", "2500.0" ],
                 [ row["Date"], row["Description"], row["Vendor"], row["Paid by card"].capitalize, row["Amount"] ]
  end

  test "an unknown vendor is not found" do
    get vendor_payment_path(SecureRandom.uuid, year: @year)
    assert_response :not_found

    get vendor_payment_path("nope", year: @year)
    assert_response :not_found
  end

  test "another family's merchant is not found" do
    sign_in users(:empty)

    get vendor_payment_path(@acme.id, year: @year)

    assert_response :not_found
  end

  test "malformed parameters fall back to the defaults" do
    get vendor_payments_path(year: [ "x" ], threshold: "Infinity")

    assert_response :success
  end

  test "Reports links to the report" do
    get reports_path

    assert_response :success
    assert_select "a[href=?]", vendor_payments_path
  end
end
