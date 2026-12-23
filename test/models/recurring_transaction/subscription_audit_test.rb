require "test_helper"

class RecurringTransaction::SubscriptionAuditTest < ActiveSupport::TestCase
  Audit = RecurringTransaction::SubscriptionAudit

  setup do
    @family = families(:dylan_family)
    @account = accounts(:depository)
    @family.recurring_transactions.destroy_all
  end

  test "a plain active subscription is counted but not flagged" do
    create_subscription(name: "STREAMFLIX", amount: 15)

    audit = Audit.new(@family)

    assert_empty audit.findings
    assert_equal 1, audit.summary.subscription_count
    assert_equal Money.new(15, "USD"), audit.summary.monthly
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "two subscriptions to one merchant flag the cheaper one and save its cost" do
    create_subscription(name: "STREAMFLIX Premium", amount: 22, merchant: merchants(:netflix))
    basic = create_subscription(name: "STREAMFLIX Basic", amount: 9, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_equal [ basic ], audit.findings.map(&:series)
    assert_equal [ :duplicate ], audit.findings.first.signals
    assert_equal Money.new(108, "USD"), audit.summary.savings_annual
    assert_equal Money.new(9, "USD"), audit.summary.savings_monthly
  end

  test "same name without a merchant groups by normalised name, other names stay apart" do
    create_subscription(name: "Gym Club", amount: 30)
    dup = create_subscription(name: "gym   club", amount: 12, day: 21)
    create_subscription(name: "Newsletter", amount: 5, day: 22)

    assert_equal [ dup ], Audit.new(@family).findings.map(&:series)
  end

  test "a trial that ended recently and bills now counts towards savings" do
    series = create_subscription(name: "APP PRO", amount: 8, trial_ends_on: Date.current - 10)

    finding = Audit.new(@family).findings.sole

    assert_equal series, finding.series
    assert_includes finding.signals, :trial_converted
    assert_equal Money.new(96, "USD"), Audit.new(@family).summary.savings_annual
  end

  test "a trial that ended long ago or has yet to end is not flagged as converted" do
    create_subscription(name: "OLD TRIAL", amount: 8, trial_ends_on: Date.current - 200)
    create_subscription(name: "NEW TRIAL", amount: 8, trial_ends_on: Date.current + 5, day: 21)

    assert_empty Audit.new(@family).findings
  end

  test "an annual plan renewing soon is listed but saves nothing" do
    create_subscription(name: "CLOUD YEARLY", amount: 120, renews_on: Date.current + 20, interval: :yearly)

    audit = Audit.new(@family)

    assert_equal [ :renewal_soon ], audit.findings.sole.signals
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
    assert_in_delta 10, audit.findings.sole.monthly.amount, 0.001
  end

  test "a price rise in the last year is annualised into price creep, not savings" do
    series = create_subscription(name: "STREAMFLIX", amount: 25)
    series.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 20,
                                           new_amount: 25, currency: "USD", source: "detected")
    series.recurring_price_changes.create!(effective_on: 3.years.ago.to_date, previous_amount: 10,
                                           new_amount: 20, currency: "USD", source: "detected")

    audit = Audit.new(@family)

    assert_equal [ :price_rise ], audit.findings.sole.signals
    assert_equal Money.new(60, "USD"), audit.summary.price_creep_annual
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "a price cut is not a rise" do
    series = create_subscription(name: "STREAMFLIX", amount: 15)
    series.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 20,
                                           new_amount: 15, currency: "USD", source: "detected")

    assert_empty Audit.new(@family).findings
  end

  test "a subscription nothing has charged for over a cycle and a half is flagged and saves nothing" do
    series = create_subscription(name: "GONE", amount: 10, trial_ends_on: Date.current - 5)
    series.update_columns(created_at: 6.months.ago, last_occurrence_date: 3.months.ago.to_date)

    finding = Audit.new(@family).findings.sole

    assert_includes finding.signals, :no_recent_payment
    assert_not finding.savings?, "a series nobody charges saves nothing"
    assert_equal Money.new(0, "USD"), Audit.new(@family).summary.savings_annual
  end

  test "a subscription declared moments ago is not read as silent" do
    series = create_subscription(name: "FRESH", amount: 10)
    series.update_columns(last_occurrence_date: 3.months.ago.to_date)

    assert_empty Audit.new(@family).findings
  end

  test "bills, income and paused subscriptions are out of scope" do
    create_subscription(name: "A", amount: 10, bill_type: "bill", trial_ends_on: Date.current - 1)
    create_subscription(name: "B", amount: 10, status: "inactive", trial_ends_on: Date.current - 1, day: 21)
    create_subscription(name: "C", amount: -10, bill_type: "income", trial_ends_on: Date.current - 1, day: 22)

    audit = Audit.new(@family)

    assert_empty audit.findings
    assert_equal 0, audit.summary.subscription_count
  end

  test "another family's subscriptions are never read" do
    create_subscription(name: "MINE", amount: 10, trial_ends_on: Date.current - 1)

    audit = Audit.new(families(:empty), series_scope: RecurringTransaction.all)

    assert_equal 0, audit.summary.subscription_count
  end

  test "a series scope narrows what is audited" do
    create_subscription(name: "ONE", amount: 10, trial_ends_on: Date.current - 1)

    narrowed = Audit.new(@family, series_scope: @family.recurring_transactions.none)

    assert_equal 0, narrowed.summary.subscription_count
  end

  test "a currency that cannot be converted is counted and kept out of the totals" do
    create_subscription(name: "FOREIGN", amount: 10, currency: "EUR", trial_ends_on: Date.current - 1)
    ExchangeRate.delete_all

    audit = Audit.new(@family)

    assert_equal 1, audit.summary.unconvertible
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
    assert_equal 1, audit.findings.size, "an unconvertible series still shows, unpriced"
    assert_nil audit.findings.first.monthly
  end

  test "findings are costliest first" do
    create_subscription(name: "SMALL", amount: 4, trial_ends_on: Date.current - 1)
    create_subscription(name: "BIG", amount: 40, trial_ends_on: Date.current - 1, day: 21)

    assert_equal %w[BIG SMALL], Audit.new(@family).findings.map { |finding| finding.series.name }
  end

  private
    def create_subscription(name:, amount:, merchant: nil, day: 12, interval: :monthly, currency: "USD",
                            bill_type: "subscription", status: "active", **attrs)
      due = Date.current + 15
      series = @family.recurring_transactions.create!(
        name: name, merchant: merchant, account: @account, amount: amount, currency: currency,
        expected_day_of_month: day, anchor_date: due, last_occurrence_date: Date.current - 5,
        next_expected_date: due, status: status, bill_type: bill_type, manual: true, **attrs
      )
      if interval == :yearly
        series.recurrence_rules.destroy_all
        series.recurrence_rules.create!(frequency: "yearly", interval: 1, day_of_month: day, month_of_year: due.month)
      end
      series.reload
    end
end
