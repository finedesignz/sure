class RecurringTransaction
  # Reviews a family's active subscriptions for money that is probably being
  # spent by accident, and totals what cancelling it would save.
  #
  # Sure holds charges, not usage, so "unused" is never observed. Each finding
  # carries signals that point at forgotten or redundant spending:
  #
  #   * savings signals count towards the saving, because dropping the series
  #     is the natural response: :duplicate (another live subscription to the
  #     same merchant under the same name that costs more) and
  #     :trial_converted (a trial that ended recently and has been charged
  #     since).
  #   * attention signals are listed but not counted: :same_merchant (live
  #     subscriptions to one merchant under different names, which may be
  #     tiers of one service or separate services, such as iCloud and Apple
  #     Music; Sure cannot tell, so it asks and counts nothing), :renewal_soon (decide
  #     before an annual plan renews), :price_rise (see PriceChangeDetector
  #     for how the change is found), :no_recent_payment (nothing charged for
  #     as long as the Cleaner would wait; probably cancelled already, so
  #     pausing it clears the list and saves nothing).
  #
  # Price rises are totalled separately as "price creep" so that a series that
  # is both flagged and raised its price is not double counted. Converting
  # between currencies reads (and may cache) exchange rates, as the Bills
  # totals do.
  class SubscriptionAudit
    # A trial that ended further back than this is an ordinary subscription now.
    TRIAL_LOOKBACK_DAYS = 90
    RENEWAL_LOOKAHEAD_DAYS = 45
    PRICE_RISE_WINDOW_DAYS = 365
    # A charge this soon after a cancellation can be the final bill.
    FINAL_BILL_DAYS = 31
    SAVINGS_SIGNALS = %i[duplicate trial_converted].freeze

    Finding = Data.define(:series, :signals, :monthly, :price_increase_annual, :last_charged_on, :kept) do
      # A plan the duplicate savings assume is kept cannot also be counted as
      # one to drop.
      def savings?
        signals.intersect?(kept ? SAVINGS_SIGNALS - %i[trial_converted] : SAVINGS_SIGNALS)
      end

      def annual
        monthly && monthly * 12
      end
    end

    Summary = Data.define(:monthly, :annual, :savings_monthly, :savings_annual, :price_creep_annual,
                          :subscription_count, :flagged_count, :unconvertible)

    attr_reader :family, :as_of

    # series_scope narrows the subscriptions read, e.g. to those the signed-in
    # user may see.
    def initialize(family, series_scope: family.recurring_transactions, as_of: Date.current)
      @family = family
      @series_scope = series_scope
      @as_of = as_of
    end

    # Flagged series, costliest first. A series that fails currency conversion
    # sorts last rather than dropping out.
    def findings
      @findings ||= all_findings.select { |finding| finding.signals.any? }
                                .sort_by { |finding| -(finding.monthly&.amount || 0) }
    end

    def summary
      @summary ||= begin
        unconvertible = all_findings.count { |finding| finding.monthly.nil? }
        saving = findings.select(&:savings?)

        Summary.new(
          monthly: sum(all_findings.filter_map(&:monthly)),
          annual: sum(all_findings.filter_map(&:annual)),
          savings_monthly: sum(saving.filter_map(&:monthly)),
          savings_annual: sum(saving.filter_map(&:annual)),
          price_creep_annual: sum(findings.reject { |finding| finding.signals.include?(:no_recent_payment) }
                                          .filter_map(&:price_increase_annual)),
          subscription_count: all_findings.size,
          flagged_count: findings.size,
          unconvertible: unconvertible
        )
      end
    end

    private
      def subscriptions
        @subscriptions ||= active_series.reject { |series| cancelled?(series) }
      end

      def active_series
        @active_series ||= @series_scope
                             .where(family_id: family.id)
                             .active
                             .outflows
                             .typed_subscription
                             .includes(:recurrence_rules, :recurring_price_changes, merchant: { logo_attachment: :blob })
                             .to_a
                             .reject(&:one_off?)
      end

      # Already cancelled with the merchant, so there is nothing left to decide,
      # though its schedule runs on until the series is paused. One charged long
      # after its cancellation is still being paid for, whatever its date says.
      def cancelled?(series)
        cancelled_on = series.cancelled_on
        return false if cancelled_on.nil? || cancelled_on > as_of

        charged = last_charge_on(series)
        charged.nil? || charged <= cancelled_on + FINAL_BILL_DAYS
      end

      # Set to end on a later day: counted until then, but the user has decided,
      # so it draws no advice.
      def leaving?(series)
        series.cancelled_on.present? && series.cancelled_on > as_of
      end

      def all_findings
        @all_findings ||= build_findings
      end

      def build_findings
        duplicates = duplicate_ids
        same_merchant = same_merchant_ids

        subscriptions.map do |series|
          signals = []
          unless leaving?(series)
            signals << :duplicate if duplicates.include?(series.id)
            signals << :same_merchant if same_merchant.include?(series.id) && !duplicates.include?(series.id)
            signals << :trial_converted if trial_converted?(series)
            signals << :renewal_soon if renewal_soon?(series)
            signals << :price_rise if price_increase_annual(series)
            signals << :no_recent_payment if no_recent_payment?(series)
          end

          Finding.new(
            series: series,
            signals: signals,
            monthly: monthly_in_family_currency(series),
            price_increase_annual: price_increase_annual(series),
            last_charged_on: last_charge_on(series),
            kept: kept_ids.include?(series.id)
          )
        end
      end

      # Live subscriptions Sure can price and that are being charged; a series
      # that cannot be converted, that has never been charged or not lately (so
      # is not what the user is paying for) or that is already set to end,
      # neither competes nor is flagged.
      def comparable_subscriptions
        @comparable_subscriptions ||= subscriptions.select do |series|
          monthly_in_family_currency(series) && last_charge_on(series) && !no_recent_payment?(series) && !leaving?(series)
        end
      end

      # The same service twice: one merchant (or none) under one plan name. Plans
      # strictly cheaper than the costliest, compared in the family currency,
      # are candidates to drop, usually an upgrade left behind or a second
      # account. Plans tied at the top price cannot be told apart by cost, so
      # they are only listed to check.
      def duplicate_ids
        duplicate_analysis.first
      end

      # One merchant (or one bank text, without a merchant) under several plan
      # names or none (tiers of one service or different services?) or tied
      # plans: the data cannot say, so every member is only listed.
      def same_merchant_ids
        by_merchant = comparable_subscriptions.group_by { |series| series.merchant_id || Matcher.normalize_name(series.name) }.values
                                              .select { |group| distinct_or_unnamed?(group) }
                                              .flatten.map(&:id)
        (by_merchant + duplicate_analysis[1]).to_set
      end

      def distinct_or_unnamed?(group)
        names = group.map { |series| plan_name(series) }
        group.many? && (names.any?(&:nil?) || names.uniq.many?)
      end

      # One of the costliest plans of each doubled-up service, preferring one
      # that is not a converted trial.
      def kept_ids
        duplicate_analysis[2]
      end

      def duplicate_analysis
        @duplicate_analysis ||= begin
          duplicates = []
          tied = []
          kept = []

          comparable_subscriptions.select { |series| plan_name(series) }
                                  .group_by { |series| [ series.merchant_id, plan_name(series) ] }.values
                                  .select { |group| group.size > 1 }
                                  .each do |group|
            # To the cent: a yearly and a monthly plan of the same cost differ
            # by float noise in their monthly equivalents.
            top = group.map { |series| monthly_cost(series) }.max
            at_top, cheaper = group.partition { |series| monthly_cost(series) == top }
            duplicates.concat(cheaper.map(&:id))
            tied.concat(at_top.map(&:id)) if at_top.size > 1
            kept << (at_top.find { |series| !trial_converted?(series) } || at_top.first).id if cheaper.any?
          end

          [ duplicates.to_set, tied, kept.to_set ]
        end
      end

      # To the cent, or to the family currency's unit where that is finer.
      def comparison_places
        @comparison_places ||= [ Money::Currency.new(family.currency).default_precision, 2 ].max
      end

      def monthly_cost(series)
        monthly_in_family_currency(series).amount.round(comparison_places)
      end

      # What tells a merchant's plans apart, or nil when nothing does: a detected
      # series has no name or only the bank's text, and the edit form saves the
      # merchant's name as the series' own.
      def plan_name(series)
        name = Matcher.normalize_name(series.name)
        shared = [ series.merchant&.name, series.matcher_hints["detected_name"] ].compact.map { |text| Matcher.normalize_name(text) }
        name unless name.blank? || shared.include?(name)
      end

      # Ended before today and charged since: a trial ending today has not
      # billed yet, and one with no charge after it may still be free. One that
      # nothing has charged lately saves nothing by being dropped.
      def trial_converted?(series)
        ended = series.trial_ends_on
        return false if no_recent_payment?(series) || ended.blank? || ended >= as_of || ended < as_of - TRIAL_LOOKBACK_DAYS

        charged = last_charge_on(series)
        charged.present? && charged >= ended
      end

      def renewal_soon?(series)
        series.renews_on.present? && series.renews_on.between?(as_of, as_of + RENEWAL_LOOKAHEAD_DAYS)
      end

      # Annualised net movement of the price over the window: from what the
      # earliest recorded change replaced to where the latest one landed, so a
      # rise that was later reversed and recorded nets out. (The detector does
      # not record a return to a declared amount, so for a declared series the
      # rise can outlive its reversal.) Changes in another currency than the
      # series' are left out, since their amounts are not comparable. (Summing each change's own size
      # overstates a declared series, whose changes all start from its
      # declared amount.) Nil unless the net is a rise. Memoised per series:
      # the price rows are preloaded, so this costs no queries.
      def price_increase_annual(series)
        @price_increase_annual ||= {}
        return @price_increase_annual[series.id] if @price_increase_annual.key?(series.id)

        @price_increase_annual[series.id] = compute_price_increase_annual(series)
      end

      def compute_price_increase_annual(series)
        window = (as_of - PRICE_RISE_WINDOW_DAYS)..as_of
        history = comparable_history(series)
        in_window = history.select { |change| window.cover?(change.effective_on) }
        return nil if in_window.empty?

        net = in_window.last.new_amount - price_at_window_start(history, in_window.first)
        return nil unless net.positive?

        Money.new(net * series.schedule.occurrences_per_year, series.currency).exchange_to(family.currency)
      rescue Money::ConversionError, Money::Currency::UnknownCurrencyError
        nil
      end

      # The price changes that can be compared with today's price, oldest
      # first: an amount from before a change of currency, or from before a
      # change of how often the bill comes, measures something else.
      def comparable_history(series)
        history = series.recurring_price_changes.reject { |change| change.effective_on > as_of }
                        .sort_by { |change| [ change.effective_on, change.created_at ] }
        boundary = history.rindex { |change| change.currency != series.currency || change.recorded_by_rescheduled? }

        boundary ? history.drop(boundary + 1) : history
      end

      # What the price was when the window opened. A declared series records
      # every change against its declared amount, so where the change just
      # before was made against that same amount, the price it landed on is
      # the start. A different amount means the series was edited since, and
      # the edit stands.
      def price_at_window_start(history, first_in_window)
        position = history.index(first_in_window)
        earlier = history[position - 1] if position.positive?

        earlier&.previous_amount == first_in_window.previous_amount ? earlier.new_amount : first_in_window.previous_amount
      end

      # Nothing charged for as long as the Cleaner waits before retiring a
      # series (RecurringTransaction#staleness_threshold_date), counting
      # payments marked on its occurrences as well as the last bank match: a
      # series paid by hand never advances last_occurrence_date. A series
      # declared since then has had no chance to be charged.
      def no_recent_payment?(series)
        # Not yet due for the first time (declared ahead of its start).
        return false if series.last_occurrence_date > as_of

        threshold = series.staleness_threshold_date
        charged = last_charge_on(series)
        series.created_at.to_date < threshold && (charged.nil? || charged < threshold)
      end

      # When the series was last actually paid: the bank match behind
      # last_occurrence_date (for a declared series that is only its first due
      # date until a match raises occurrence_count) or the date a payment was
      # recorded on an occurrence. Dates after today are evidence of nothing:
      # a bill can be marked paid ahead of its due date.
      def last_charge_on(series)
        matched = series.last_occurrence_date if !series.manual? || series.occurrence_count.positive?
        [ matched, last_paid_on[series.id] ].compact.select { |date| date <= as_of }.max
      end

      def last_paid_on
        @last_paid_on ||= RecurringAllocation.confirmed
                                             .joins(:recurring_occurrence)
                                             .where(recurring_occurrences: { recurring_transaction_id: active_series.map(&:id) })
                                             .where(paid_on: ..as_of)
                                             .group("recurring_occurrences.recurring_transaction_id")
                                             .maximum(:paid_on)
      end

      def monthly_in_family_currency(series)
        @monthly ||= {}
        return @monthly[series.id] if @monthly.key?(series.id)

        @monthly[series.id] = begin
          series.monthly_equivalent_amount.abs.exchange_to(family.currency)
        rescue Money::ConversionError, Money::Currency::UnknownCurrencyError
          nil
        end
      end

      def sum(amounts)
        amounts.reduce(Money.new(0, family.currency), :+)
      end
  end
end
