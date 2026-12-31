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

    # The breadcrumb and the "All vendors" link both lead back with it.
    get vendor_payment_path(@acme.id, year: @year, threshold: "3000")
    assert_select "a[href=?]", vendor_payments_path(year: @year, threshold: "3000"), minimum: 2
    assert_select "a[href=?]", vendor_payments_path(year: @year), count: 0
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

  test "hostile parameters do not break either page or export" do
    bad = [
      { threshold: { a: "1" } }, { threshold: [ "1" ] }, { threshold: "1\u00001" }, { threshold: "1e1000000" },
      { page: "-1" }, { page: "0" }, { page: "9" * 30 }, { per_page: [ "1" ] }, { per_page: { a: "1" } }
    ]

    bad.each do |params|
      get vendor_payments_path(year: @year, **params)
      assert_response :success, params.inspect

      get vendor_payment_path(@acme.id, year: @year, **params)
      assert_response :success, params.inspect
    end

    get vendor_payments_path(format: :csv, year: @year, threshold: "1e1000000")
    assert_equal VendorPayments.threshold_for(@year), CSV.parse(response.body, headers: true).first["Threshold"].to_i
  end

  test "a threshold of zero is used as typed" do
    get vendor_payments_path(format: :csv, year: @year, threshold: "0")

    assert_equal "0.0", CSV.parse(response.body, headers: true).first["Threshold"]
  end

  test "a threshold takes as many decimal places as the currency has" do
    @family.update!(currency: "BTC")

    get vendor_payments_path(format: :csv, year: @year, threshold: "0.006")
    assert_equal "0.006", CSV.parse(response.body, headers: true).first["Threshold"]

    @family.update!(currency: "JPY")

    get vendor_payments_path(format: :csv, year: @year, threshold: "1999.4")
    assert_nil CSV.parse(response.body, headers: true).first["Threshold"]
  end

  test "shows amounts in whole currency units" do
    get vendor_payments_path(year: @year, threshold: "2000")

    assert_select "p", text: I18n.t("vendor_payments.index.threshold_in_use", amount: "$2,000.00")
    assert_select "td", text: "$2,500.00"
  end

  test "exports in a currency without decimal places" do
    @family.update!(currency: "JPY")
    ExchangeRate.create!(from_currency: "USD", to_currency: "JPY", date: Date.new(@year, 1, 1), rate: 150)

    get vendor_payments_path(format: :csv, year: @year)
    assert_response :success
    assert_equal "375000", CSV.parse(response.body, headers: true).first["Total paid"]

    @entry.update!(currency: "JPY", amount: 900)
    get vendor_payment_path(@acme.id, format: :csv, year: @year)
    assert_response :success
    assert_equal "900", CSV.parse(response.body, headers: true).first["Amount"]
  end

  test "a payment with no exchange rate says so in the drill-down and its export" do
    @entry.update!(currency: "CHF")

    get vendor_payment_path(@acme.id, year: @year)
    assert_select "span", text: I18n.t("vendor_payments.show.no_rate")

    get vendor_payment_path(@acme.id, format: :csv, year: @year)
    assert_equal "yes", CSV.parse(response.body, headers: true).first["Missing rate"]
  end

  test "the drill-down uses the family's date format" do
    @family.update!(date_format: "%d/%m/%Y")

    get vendor_payment_path(@acme.id, year: @year)

    assert_select "td", text: "15/03/#{@year}"
  end

  test "the Reports navigation item stays active on the report's pages" do
    [ vendor_payments_path, vendor_payment_path(@acme.id, year: @year) ].each do |path|
      get path

      assert_select "a[aria-current=page][href=?]", reports_path, minimum: 1
    end
  end

  test "a converted refund keeps saying it is money back" do
    ExchangeRate.create!(from_currency: "CHF", to_currency: "USD", date: Date.new(@year, 1, 1), rate: 2)
    create_transaction(account: accounts(:depository), amount: -50, currency: "CHF",
      date: Date.new(@year, 1, 1), merchant: @acme, name: "Refund")

    get vendor_payment_path(@acme.id, year: @year)

    assert_select "span.block", text: I18n.t("vendor_payments.show.money_back", amount: "$100.00")
  end

  test "a year with only unnamed payments does not also claim there are none" do
    @entry.entryable.update!(merchant: nil)

    get vendor_payments_path(year: @year)

    assert_select "a[href=?]", vendor_payment_path(VendorPayments::NO_VENDOR_ID, year: @year)
    assert_no_match I18n.t("vendor_payments.index.empty_title", year: @year), response.body
  end

  test "Reports links to the report" do
    get reports_path

    assert_response :success
    assert_select "a[href=?]", vendor_payments_path
  end
end
