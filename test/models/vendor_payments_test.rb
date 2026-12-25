require "test_helper"

class VendorPaymentsTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @year = Date.current.year - 1
    @acme = @family.merchants.create!(name: "Acme Design")
  end

  test "totals a year's payments by merchant, apart from what a card paid" do
    pay @acme, 1_500
    pay @acme, 700, date: Date.new(@year, 12, 31)
    pay @acme, 400, account: accounts(:credit_card)
    pay @acme, 999, date: Date.new(@year - 1, 12, 31)
    pay @acme, 999, date: Date.new(@year + 1, 1, 1)

    vendor = vendor_named("Acme Design")

    assert_equal 3, vendor.payments_count
    assert_equal 2_200, vendor.other_total
    assert_equal 400, vendor.card_total
    assert_equal 2_600, vendor.total
    assert_equal 0, vendor.unconverted_count
  end

  test "only what was not paid by card counts toward the threshold" do
    pay @acme, 1_999.99
    pay @acme, 5_000, account: accounts(:credit_card)

    assert_not vendor_named("Acme Design").meets?(BigDecimal("2000"))

    pay @acme, 0.01

    assert vendor_named("Acme Design").meets?(BigDecimal("2000"))
    assert_not vendor_named("Acme Design").meets?(nil)
  end

  test "money back is totalled apart and a merchant that only paid in is not a vendor" do
    pay @acme, 300
    pay @acme, -50
    customer = @family.merchants.create!(name: "A Customer")
    pay customer, -4_000

    vendor = vendor_named("Acme Design")

    assert_equal 300, vendor.total
    assert_equal 50, vendor.refunds_total
    assert_equal [ "Acme Design" ], report.vendors.map(&:name)
    assert_empty report.payments(customer.id).to_a
    assert_equal [ 300, -50 ].sort, report.payments(vendor.id).map { |entry| entry.amount.to_i }.sort
  end

  test "transfers, excluded and pending entries are not payments" do
    pay @acme, 100
    %w[funds_movement cc_payment loan_payment investment_contribution].each { |kind| pay @acme, 1_000, kind: kind }
    pay @acme, 1_000, excluded: true
    pay @acme, 1_000, extra: { "plaid" => { "pending" => true } }
    pay @acme, 25, kind: "one_time"

    vendor = vendor_named("Acme Design")

    assert_equal 2, vendor.payments_count
    assert_equal 125, vendor.total
  end

  test "a split payment counts through its parts" do
    entry = pay(@acme, 900)
    other = @family.merchants.create!(name: "Other Supplier")
    entry.split!([
      { name: "Labor", amount: 600 },
      { name: "Parts", amount: 300, merchant_id: other.id }
    ])

    assert_equal 600, vendor_named("Acme Design").total
    assert_equal 300, vendor_named("Other Supplier").total
  end

  test "the parts of a split payment to one merchant are one payment" do
    pay(@acme, 900).split!([ { name: "Labor", amount: 600 }, { name: "Parts", amount: 300 } ])

    assert_equal 1, vendor_named("Acme Design").payments_count
    assert_equal 900, vendor_named("Acme Design").total
  end

  test "each converted payment is rounded before it is totalled and compared" do
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: Date.new(@year, 1, 1), rate: 1.5)
    pay @acme, 1_333.33, currency: "EUR"

    vendor = vendor_named("Acme Design")

    assert_equal BigDecimal("2000.00"), vendor.total
    assert vendor.meets?(BigDecimal("2000"))
    assert_equal vendor.total, report.payments(vendor.id).sum { |entry| entry["converted_amount"] }
  end

  test "money in with no merchant and no rate is not a missing amount" do
    pay nil, 80
    pay nil, -9_000, currency: "CHF"

    assert_equal 0, report.unassigned.unconverted_count
  end

  test "merchants of the same name are one payee" do
    bank_merchant = ProviderMerchant.create!(name: "ACME DESIGN ", source: "plaid", provider_merchant_id: "acme-1")
    pay @acme, 100
    pay bank_merchant, 200

    assert_equal 1, report.vendors.size
    assert_equal 300, report.vendors.first.total
    assert_equal 2, report.payments(report.vendors.first.id).to_a.size
    assert_equal 2, report.payments(bank_merchant.id).to_a.size
  end

  test "payments that name no merchant are totalled on their own, without money in" do
    pay nil, 250
    pay nil, -5_000

    assert_empty report.vendors
    assert_equal 1, report.unassigned.payments_count
    assert_equal 250, report.unassigned.total
    assert_equal 0, report.unassigned.refunds_total
    assert_not report.unassigned.meets?(BigDecimal("1"))
    assert_equal [ 250 ], report.payments(VendorPayments::NO_VENDOR_ID).map(&:amount)
  end

  test "converts each payment at its date's rate and counts those with none" do
    ExchangeRate.create!(from_currency: "EUR", to_currency: "USD", date: Date.new(@year, 6, 1), rate: 1.5)
    pay @acme, 100, currency: "EUR", date: Date.new(@year, 6, 1)
    pay @acme, 100, currency: "CHF"

    vendor = vendor_named("Acme Design")

    assert_equal 150, vendor.total
    assert_equal 1, vendor.unconverted_count
    converted = report.payments(vendor.id).map { |entry| [ entry.currency, entry["converted_amount"] ] }.to_h
    assert_equal 150, converted["EUR"]
    assert_nil converted["CHF"]
  end

  test "counts only the accounts in the member's finances" do
    member = users(:family_member)
    private_account = @family.accounts.create!(
      name: "Admin only", owner: @user, balance: 0, currency: "USD", accountable: Depository.new
    )
    pay @acme, 100, account: private_account

    assert_equal 100, vendor_named("Acme Design").total

    member_report = VendorPayments.new(@family, user: member, year: @year)
    assert_empty member_report.vendors
    assert_nil member_report.vendor_name(@acme.id)
    assert_empty member_report.payments(@acme.id).to_a
  end

  test "leaves out accounts excluded from reports" do
    pay @acme, 100
    accounts(:depository).update!(exclude_from_reports: true)

    assert_empty report.vendors
  end

  test "an id that is no merchant of the member's has no name" do
    assert_nil report.vendor_name("not-a-uuid")
    assert_nil report.vendor_name(SecureRandom.uuid)
  end

  test "the threshold rose to 2,000 dollars for 2026 payments" do
    assert_equal 600, VendorPayments.threshold_for(2025)
    assert_equal 2_000, VendorPayments.threshold_for(2026)
  end

  test "a family reporting in another currency has no default threshold" do
    @family.update!(currency: "EUR")

    assert_nil report.default_threshold
  end

  private
    def report
      VendorPayments.new(@family.reload, user: @user, year: @year)
    end

    def vendor_named(name)
      report.vendors.find { |vendor| vendor.name == name }
    end

    def pay(merchant, amount, date: Date.new(@year, 3, 15), account: accounts(:depository), currency: "USD",
            kind: "standard", excluded: false, extra: {})
      entry = create_transaction(
        account: account, amount: amount, date: date, currency: currency, excluded: excluded,
        merchant: merchant, kind: kind, name: "Payment"
      )
      entry.entryable.update_columns(extra: extra) if extra.any?
      entry
    end
end
