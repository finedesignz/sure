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

  test "one service paid for twice under one name flags the cheaper one and saves its cost" do
    create_subscription(name: "STREAMFLIX", amount: 22, merchant: merchants(:netflix))
    basic = create_subscription(name: "streamflix ", amount: 9, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_equal [ basic ], audit.findings.map(&:series)
    assert_equal [ :duplicate ], audit.findings.first.signals
    assert_equal Money.new(108, "USD"), audit.summary.savings_annual
    assert_equal Money.new(9, "USD"), audit.summary.savings_monthly
  end

  test "plans of one service tied on price are listed to check and never counted" do
    first = create_subscription(name: "STREAMFLIX", amount: 15, merchant: merchants(:netflix))
    second = create_subscription(name: "STREAMFLIX", amount: 15, merchant: merchants(:netflix),
                                 account: accounts(:credit_card))

    audit = Audit.new(@family)

    assert_equal [ first, second ].map(&:id).sort, audit.findings.map { |finding| finding.series.id }.sort
    assert audit.findings.all? { |finding| finding.signals == [ :same_merchant ] }
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "a yearly and a monthly plan of the same cost tie despite float noise" do
    create_subscription(name: "Plan", amount: 10, merchant: merchants(:netflix))
    create_subscription(name: "Plan", amount: 120, merchant: merchants(:netflix), day: 20, interval: :yearly)

    audit = Audit.new(@family)

    assert_equal 2, audit.findings.size
    assert audit.findings.all? { |finding| finding.signals == [ :same_merchant ] }
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "price changes recorded in another currency than the series' are left out" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    series.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 10,
                                           new_amount: 15, currency: "EUR", source: "detected")

    assert_empty Audit.new(@family).findings
  end

  test "different names under one merchant are listed to check and never counted" do
    first = create_subscription(name: "iCloud", amount: 3, merchant: merchants(:netflix))
    second = create_subscription(name: "Apple Music", amount: 11, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_equal [ second, first ], audit.findings.map(&:series)
    assert audit.findings.all? { |finding| finding.signals == [ :same_merchant ] }
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "detected series known only by their merchant are listed to check and never counted" do
    first = create_subscription(name: nil, amount: 3, merchant: merchants(:netflix))
    second = create_subscription(name: nil, amount: 11, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_equal [ second, first ], audit.findings.map(&:series)
    assert audit.findings.all? { |finding| finding.signals == [ :same_merchant ] }
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "plans named after their merchant, as the edit form saves a detected one, are only listed" do
    create_subscription(name: "Netflix", amount: 3, merchant: merchants(:netflix))
    create_subscription(name: "netflix", amount: 11, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_equal [ [ :same_merchant ], [ :same_merchant ] ], audit.findings.map(&:signals)
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "a named plan and one known only by the same merchant are listed to check" do
    create_subscription(name: "Netflix", amount: 22, merchant: merchants(:netflix))
    create_subscription(name: nil, amount: 9, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_equal [ [ :same_merchant ], [ :same_merchant ] ], audit.findings.map(&:signals)
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "a subscription already cancelled is left out and does not compete with a live one" do
    create_subscription(name: "STREAMFLIX", amount: 20, merchant: merchants(:netflix), cancelled_on: Date.current)
    create_subscription(name: "STREAMFLIX", amount: 10, merchant: merchants(:netflix), day: 20)

    audit = Audit.new(@family)

    assert_empty audit.findings
    assert_equal 1, audit.summary.subscription_count
    assert_equal Money.new(10, "USD"), audit.summary.monthly
  end

  test "a plan declared but never charged does not compete with the one being paid" do
    create_subscription(name: "STREAMFLIX", amount: 9, merchant: merchants(:netflix))
    create_subscription(name: "STREAMFLIX", amount: 22, merchant: merchants(:netflix), day: 20, occurrence_count: 0)

    audit = Audit.new(@family)

    assert_empty audit.findings
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "a price rise on a subscription nothing charges any more is not price creep" do
    series = create_subscription(name: "GONE", amount: 20)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: 8.months.ago.to_date)
    series.recurring_price_changes.create!(effective_on: 9.months.ago.to_date, previous_amount: 10,
                                           new_amount: 20, currency: "USD", source: "detected")

    audit = Audit.new(@family)

    assert_includes audit.findings.sole.signals, :no_recent_payment
    assert_equal Money.new(0, "USD"), audit.summary.price_creep_annual
  end

  test "detected series sharing one bank text and no merchant are only listed" do
    [ 3, 11 ].each_with_index do |amount, index|
      create_subscription(name: "APPLE.COM/BILL", amount: amount, day: 12 + index,
                          matcher_hints: { "detected_name" => "APPLE.COM/BILL" })
    end

    audit = Audit.new(@family)

    assert_equal [ [ :same_merchant ], [ :same_merchant ] ], audit.findings.map(&:signals)
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
  end

  test "a subscription charged well after its cancellation is still being paid" do
    series = create_subscription(name: "GYM", amount: 40, cancelled_on: Date.current - 70)
    assert_equal 1, Audit.new(@family).summary.subscription_count

    series.update_columns(last_occurrence_date: Date.current - 50)
    assert_equal 0, Audit.new(@family).summary.subscription_count, "a final bill within the month is not a sign of life"

    record_payment(series, due_on: Date.current - 3, paid_on: Date.current - 3)
    assert_equal 1, Audit.new(@family).summary.subscription_count
  end

  test "a subscription cancelled from a later date still counts until then" do
    create_subscription(name: "STREAMFLIX", amount: 20, cancelled_on: Date.current + 10)

    assert_equal 1, Audit.new(@family).summary.subscription_count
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

  test "a trial ending today, or with no charge since it ended, is not converted yet" do
    create_subscription(name: "ENDS TODAY", amount: 8, trial_ends_on: Date.current)
    uncharged = create_subscription(name: "NOT BILLED", amount: 8, trial_ends_on: Date.current - 3, day: 21)
    uncharged.update_columns(last_occurrence_date: Date.current - 13)

    assert_empty Audit.new(@family).findings
  end

  test "a declared bill has not been charged until a match or a payment says so" do
    declared = create_subscription(name: "NEVER BILLED", amount: 8, trial_ends_on: Date.current - 10, day: 21,
                                   occurrence_count: 0)
    declared.update_columns(last_occurrence_date: Date.current - 12)
    early = create_subscription(name: "PAID EARLY", amount: 8, trial_ends_on: Date.current - 10, day: 22,
                                occurrence_count: 0)
    early.update_columns(last_occurrence_date: Date.current + 15)
    record_payment(early, due_on: Date.current + 15, paid_on: Date.current + 15)

    assert_empty Audit.new(@family).findings
    assert_equal Money.new(0, "USD"), Audit.new(@family).summary.savings_annual
  end

  test "an annual plan renewing soon is listed but saves nothing" do
    create_subscription(name: "CLOUD YEARLY", amount: 120, renews_on: Date.current + 20, interval: :yearly)

    audit = Audit.new(@family)

    assert_equal [ :renewal_soon ], audit.findings.sole.signals
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
    assert_in_delta 10, audit.findings.sole.monthly.amount, 0.001
  end

  test "a plan set to be cancelled counts until then and draws no advice" do
    leaving = { cancelled_on: Date.current + 10 }
    create_subscription(name: "CLOUD YEARLY", amount: 120, renews_on: Date.current + 20, interval: :yearly, **leaving)
    create_subscription(name: "APP PRO", amount: 8, day: 13, trial_ends_on: Date.current - 10, **leaving)
    create_subscription(name: "STREAMFLIX", amount: 22, day: 14, merchant: merchants(:netflix), **leaving)
    create_subscription(name: "STREAMFLIX", amount: 9, day: 20, merchant: merchants(:netflix))
    dearer = create_subscription(name: "GYM", amount: 25, day: 21, **leaving)
    dearer.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 20,
                                           new_amount: 25, currency: "USD", source: "detected")
    quiet = create_subscription(name: "GONE", amount: 5, day: 22, **leaving)
    quiet.update_columns(created_at: 12.months.ago, last_occurrence_date: 8.months.ago.to_date)

    audit = Audit.new(@family)

    assert_empty audit.findings
    assert_equal 6, audit.summary.subscription_count
    assert_equal Money.new(0, "USD"), audit.summary.price_creep_annual
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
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

  test "a declared series counts only the rise since the price it had when the year began" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    series.recurring_price_changes.create!(effective_on: 14.months.ago.to_date, previous_amount: 10,
                                           new_amount: 15, currency: "USD", source: "detected")
    series.recurring_price_changes.create!(effective_on: 1.month.ago.to_date, previous_amount: 10,
                                           new_amount: 20, currency: "USD", source: "detected")

    assert_equal Money.new(60, "USD"), Audit.new(@family).summary.price_creep_annual
  end

  test "an older change is not the baseline once the currency changed in between" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    [ [ 500, 10, 15, "USD" ], [ 420, 8, 9, "EUR" ], [ 30, 10, 20, "USD" ] ].each do |days_ago, was, now, currency|
      series.recurring_price_changes.create!(effective_on: days_ago.days.ago.to_date, previous_amount: was,
                                             new_amount: now, currency: currency, source: "detected")
    end

    assert_equal Money.new(120, "USD"), Audit.new(@family).summary.price_creep_annual
  end

  test "a rise that was later reversed nets out" do
    series = create_subscription(name: "STREAMFLIX", amount: 20)
    series.recurring_price_changes.create!(effective_on: 4.months.ago.to_date, previous_amount: 20,
                                           new_amount: 25, currency: "USD", source: "detected")
    series.recurring_price_changes.create!(effective_on: 1.month.ago.to_date, previous_amount: 25,
                                           new_amount: 20, currency: "USD", source: "detected")

    assert_empty Audit.new(@family).findings
  end

  test "a declared series whose changes all start from its declared amount is not overcounted" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    series.recurring_price_changes.create!(effective_on: 3.months.ago.to_date, previous_amount: 10,
                                           new_amount: 15, currency: "USD", source: "detected")
    series.recurring_price_changes.create!(effective_on: 1.month.ago.to_date, previous_amount: 10,
                                           new_amount: 20, currency: "USD", source: "detected")

    assert_equal Money.new(120, "USD"), Audit.new(@family).summary.price_creep_annual
  end

  test "a price change dated in the future is not a rise yet" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    series.recurring_price_changes.create!(effective_on: Date.current + 10, previous_amount: 10,
                                           new_amount: 15, currency: "USD", source: "detected")

    assert_empty Audit.new(@family).findings
  end

  test "a price cut is not a rise" do
    series = create_subscription(name: "STREAMFLIX", amount: 15)
    series.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 20,
                                           new_amount: 15, currency: "USD", source: "detected")

    assert_empty Audit.new(@family).findings
  end

  test "a subscription nothing has charged for longer than the Cleaner waits is flagged and saves nothing" do
    series = create_subscription(name: "GONE", amount: 10, trial_ends_on: Date.current - 20)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: 8.months.ago.to_date)

    finding = Audit.new(@family).findings.sole

    assert_includes finding.signals, :no_recent_payment
    assert_equal series.last_occurrence_date, finding.last_charged_on
    assert_not finding.savings?, "a series nobody charges saves nothing"
    assert_equal Money.new(0, "USD"), Audit.new(@family).summary.savings_annual
  end

  test "a converted trial that has gone quiet is only flagged as quiet" do
    series = create_subscription(name: "APP PRO", amount: 8, manual: false, trial_ends_on: Date.current - 80)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: Date.current - 70)

    assert_equal [ :no_recent_payment ], Audit.new(@family).findings.sole.signals
  end

  test "a manual subscription quiet for a few months is left alone, as the Cleaner leaves it" do
    series = create_subscription(name: "QUIET", amount: 10)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: 3.months.ago.to_date)

    assert_empty Audit.new(@family).findings
  end

  test "a payment recorded on an occurrence keeps a series from reading as silent" do
    series = create_subscription(name: "PAID BY HAND", amount: 10)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: 8.months.ago.to_date)
    record_payment(series, due_on: 7.months.ago.to_date, paid_on: 10.days.ago.to_date)

    assert_empty Audit.new(@family).findings
  end

  test "a subscription declared ahead of its first due date is not read as stopped" do
    series = create_subscription(name: "STARTS LATER", amount: 10, occurrence_count: 0)
    series.update_columns(created_at: 8.months.ago, last_occurrence_date: Date.current + 30)

    assert_empty Audit.new(@family).findings
  end

  test "a declared subscription never charged reports no charge date" do
    series = create_subscription(name: "NEVER", amount: 10, occurrence_count: 0)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: 9.months.ago.to_date)

    finding = Audit.new(@family).findings.sole

    assert_equal [ :no_recent_payment ], finding.signals
    assert_nil finding.last_charged_on
  end

  test "a subscription declared moments ago is not read as silent" do
    series = create_subscription(name: "FRESH", amount: 10)
    series.update_columns(last_occurrence_date: 8.months.ago.to_date)

    assert_empty Audit.new(@family).findings
  end

  test "bills, income and paused subscriptions are out of scope" do
    create_subscription(name: "A", amount: 10, bill_type: "bill", trial_ends_on: Date.current - 20)
    create_subscription(name: "B", amount: 10, status: "inactive", trial_ends_on: Date.current - 20, day: 21)
    create_subscription(name: "C", amount: -10, bill_type: "income", trial_ends_on: Date.current - 20, day: 22)

    audit = Audit.new(@family)

    assert_empty audit.findings
    assert_equal 0, audit.summary.subscription_count
  end

  test "another family's subscriptions are never read" do
    create_subscription(name: "MINE", amount: 10, trial_ends_on: Date.current - 20)

    audit = Audit.new(families(:empty), series_scope: RecurringTransaction.all)

    assert_equal 0, audit.summary.subscription_count
  end

  test "a series scope narrows what is audited" do
    create_subscription(name: "ONE", amount: 10, trial_ends_on: Date.current - 20)

    narrowed = Audit.new(@family, series_scope: @family.recurring_transactions.none)

    assert_equal 0, narrowed.summary.subscription_count
  end

  test "a currency that cannot be converted is counted and kept out of the totals" do
    create_subscription(name: "FOREIGN", amount: 10, currency: "EUR", trial_ends_on: Date.current - 20)
    ExchangeRate.delete_all

    audit = Audit.new(@family)

    assert_equal 1, audit.summary.unconvertible
    assert_equal Money.new(0, "USD"), audit.summary.savings_annual
    assert_equal 1, audit.findings.size, "an unconvertible series still shows, unpriced"
    assert_nil audit.findings.first.monthly
  end

  test "a currency Sure does not know is counted as unconvertible, not raised" do
    series = create_subscription(name: "IMPORTED", amount: 10, currency: "XYZ", trial_ends_on: Date.current - 20)
    series.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 5,
                                           new_amount: 10, currency: "XYZ", source: "detected")

    audit = Audit.new(@family)

    assert_equal 1, audit.summary.unconvertible
    assert_nil audit.findings.sole.monthly
  end

  test "findings are costliest first" do
    create_subscription(name: "SMALL", amount: 4, trial_ends_on: Date.current - 20)
    create_subscription(name: "BIG", amount: 40, trial_ends_on: Date.current - 20, day: 21)

    assert_equal %w[BIG SMALL], Audit.new(@family).findings.map { |finding| finding.series.name }
  end

  test "a converted trial on the plan the duplicate savings keep is not counted as well" do
    create_subscription(name: "Premium", amount: 22, merchant: merchants(:netflix), trial_ends_on: Date.current - 10)
    cheaper = create_subscription(name: "Premium", amount: 9, merchant: merchants(:netflix), day: 20)

    summary = Audit.new(@family).summary

    assert_equal cheaper.amount_money, summary.savings_monthly
    assert_equal 2, summary.flagged_count
  end

  test "plans that differ by less than a cent are still ranked in a finer currency" do
    @family.update!(currency: "KWD")
    create_subscription(name: "Premium", amount: 1.004, currency: "KWD", merchant: merchants(:netflix))
    create_subscription(name: "Premium", amount: 1.001, currency: "KWD", merchant: merchants(:netflix), day: 20)

    assert_equal Money.new(1.001, "KWD"), Audit.new(@family).summary.savings_monthly
  end

  test "a price edit that also changes how often the bill comes is not a price rise" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)

    RecurringTransaction::FrequencyPreset.apply(series, preset: "annual", day_of_month: 12, month_of_year: 3)
    series.update!(amount: 100)

    assert_predicate series.recurring_price_changes.sole, :recorded_by_rescheduled?
    assert_nil Audit.new(@family).summary.price_creep_annual.amount.nonzero?
  end

  test "a change of billing frequency alone ends what earlier price changes can be compared with" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    series.update!(amount: 15)

    RecurringTransaction::FrequencyPreset.apply(series, preset: "annual", day_of_month: 12, month_of_year: 3)
    series.save!

    assert_predicate series.recurring_price_changes.sole, :recorded_by_rescheduled?
    assert_nil Audit.new(@family).summary.price_creep_annual.amount.nonzero?
  end

  test "a change already recorded for a later date does not absorb the billing frequency boundary" do
    series = create_subscription(name: "STREAMFLIX", amount: 15)
    [ [ 2.months.ago, 10 ], [ 10.days.from_now, 12 ] ].each do |time, was|
      series.recurring_price_changes.create!(effective_on: time.to_date, previous_amount: was,
                                             new_amount: 15, currency: "USD", source: "detected")
    end

    RecurringTransaction::FrequencyPreset.apply(series, preset: "annual", day_of_month: 12, month_of_year: 3)
    series.save!

    assert series.recurring_price_changes.reload.all?(&:recorded_by_rescheduled?)
    assert_nil Audit.new(@family).summary.price_creep_annual.amount.nonzero?
  end

  test "undoing an amount on the day the billing frequency changed keeps the boundary" do
    series = create_subscription(name: "STREAMFLIX", amount: 15)
    series.recurring_price_changes.create!(effective_on: 2.months.ago.to_date, previous_amount: 10,
                                           new_amount: 15, currency: "USD", source: "detected")

    RecurringTransaction::FrequencyPreset.apply(series, preset: "annual", day_of_month: 12, month_of_year: 3)
    series.update!(amount: 100)
    series.update!(amount: 15)

    assert_predicate series.recurring_price_changes.reload.sole, :recorded_by_rescheduled?
    assert_nil Audit.new(@family).summary.price_creep_annual.amount.nonzero?
  end

  test "a price edit that keeps the billing frequency is still a price rise" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)

    RecurringTransaction::FrequencyPreset.apply(series, preset: "monthly", day_of_month: 3)
    series.update!(amount: 15)

    assert_predicate series.recurring_price_changes.sole, :recorded_by_user?
    assert_equal Money.new(60, "USD"), Audit.new(@family).summary.price_creep_annual
  end

  test "a currency round trip within the year does not keep the earlier rise" do
    series = create_subscription(name: "STREAMFLIX", amount: 10)
    [ [ 90, 10, 15, "USD" ], [ 60, 8, 9, "EUR" ] ].each do |days_ago, was, now, currency|
      series.recurring_price_changes.create!(effective_on: days_ago.days.ago.to_date, previous_amount: was,
                                             new_amount: now, currency: currency, source: "detected")
    end

    assert_empty Audit.new(@family).findings
  end

  private
    def record_payment(series, due_on:, paid_on:)
      occurrence = series.recurring_occurrences.create!(family: @family, original_due_on: due_on, due_on: due_on,
                                                        currency: series.currency, status: "paid",
                                                        closed_at: Time.current, closed_source: "user")
      occurrence.allocations.create!(allocated_amount: series.amount, currency: series.currency,
                                     state: "confirmed", source: "user_created", paid_on: paid_on)
    end

    def create_subscription(name:, amount:, merchant: nil, day: 12, interval: :monthly, currency: "USD",
                            bill_type: "subscription", status: "active", **attrs)
      due = Date.current + 15
      series = @family.recurring_transactions.create!(
        { name: name, merchant: merchant, account: @account, amount: amount, currency: currency,
          expected_day_of_month: day, anchor_date: due, last_occurrence_date: Date.current - 5,
          next_expected_date: due, status: status, bill_type: bill_type, manual: true,
          occurrence_count: 3 }.merge(attrs)
      )
      if interval == :yearly
        series.recurrence_rules.destroy_all
        series.recurrence_rules.create!(frequency: "yearly", interval: 1, day_of_month: day, month_of_year: due.month)
      end
      series.reload
    end
end
