class RecurringTransaction
  # Reviews a family's active subscriptions for money that is probably being
  # spent by accident, and totals what cancelling it would save.
  #
  # Sure holds charges, not usage, so "unused" is never observed. Each finding
  # carries signals that point at forgotten or redundant spending:
  #
  #   * savings signals count towards the saving, because dropping the series
  #     is the natural response: :duplicate (another active subscription to
  #     the same merchant that costs more) and :trial_converted (a trial that
  #     ended recently and is now billing).
  #   * attention signals are listed but not counted: :renewal_soon (decide
  #     before an annual plan renews), :price_rise (see PriceChangeDetector
  #     for how the change is found), :no_recent_payment (probably cancelled
  #     already; pausing it clears the list, saves nothing).
  #
  # Price rises are totalled separately as "price creep" so that a series that
  # is both flagged and raised its price is not double counted.
  class SubscriptionAudit
    # A trial that ended further back than this is an ordinary subscription now.
    TRIAL_LOOKBACK_DAYS = 90
    RENEWAL_LOOKAHEAD_DAYS = 45
    PRICE_RISE_WINDOW_DAYS = 365
    # Cycles of silence before an active subscription looks already cancelled.
    SILENT_CYCLES = 1.5

    SAVINGS_SIGNALS = %i[duplicate trial_converted].freeze

    Finding = Data.define(:series, :signals, :monthly, :price_increase_annual) do
      # A series nothing has charged lately saves nothing by being dropped.
      def savings?
        signals.intersect?(SAVINGS_SIGNALS) && !signals.include?(:no_recent_payment)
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
          price_creep_annual: sum(findings.filter_map(&:price_increase_annual)),
          subscription_count: all_findings.size,
          flagged_count: findings.size,
          unconvertible: unconvertible
        )
      end
    end

    private
      def subscriptions
        @subscriptions ||= @series_scope
                             .where(family_id: family.id)
                             .active
                             .outflows
                             .typed_subscription
                             .includes(:recurrence_rules, :recurring_price_changes, merchant: { logo_attachment: :blob })
                             .to_a
                             .reject(&:one_off?)
      end

      def all_findings
        @all_findings ||= build_findings
      end

      def build_findings
        duplicates = duplicate_ids

        subscriptions.map do |series|
          signals = []
          signals << :duplicate if duplicates.include?(series.id)
          signals << :trial_converted if trial_converted?(series)
          signals << :renewal_soon if renewal_soon?(series)
          signals << :price_rise if price_increase_annual(series)
          signals << :no_recent_payment if no_recent_payment?(series)

          Finding.new(
            series: series,
            signals: signals,
            monthly: monthly_in_family_currency(series),
            price_increase_annual: price_increase_annual(series)
          )
        end
      end

      # Within a merchant, everything but the costliest plan is a candidate to
      # drop: two active subscriptions to one service are usually an upgrade
      # left behind or a second account. The identity is the merchant, else the
      # normalised name, so unrelated services never group.
      def duplicate_ids
        subscriptions.group_by { |series| duplicate_group_key(series) }.values
                     .select { |group| group.size > 1 }
                     .flat_map do |group|
          keep = group.max_by { |series| [ series.monthly_equivalent_amount.abs.amount, series.id ] }
          (group - [ keep ]).map(&:id)
        end.to_set
      end

      def duplicate_group_key(series)
        series.merchant_id || Matcher.normalize_name(series.display_name)
      end

      def trial_converted?(series)
        ended = series.trial_ends_on
        ended.present? && ended <= as_of && ended >= as_of - TRIAL_LOOKBACK_DAYS
      end

      def renewal_soon?(series)
        series.renews_on.present? && series.renews_on.between?(as_of, as_of + RENEWAL_LOOKAHEAD_DAYS)
      end

      # Annualised size of the price rises recorded in the window. Memoised per
      # series: the price rows are preloaded, so this costs no queries.
      def price_increase_annual(series)
        @price_increase_annual ||= {}
        return @price_increase_annual[series.id] if @price_increase_annual.key?(series.id)

        @price_increase_annual[series.id] = compute_price_increase_annual(series)
      end

      def compute_price_increase_annual(series)
        rises = series.recurring_price_changes.select do |change|
          change.effective_on >= as_of - PRICE_RISE_WINDOW_DAYS && change.new_amount > change.previous_amount
        end
        return nil if rises.empty?

        increase = rises.sum { |change| change.new_amount - change.previous_amount }
        Money.new(increase * series.schedule.occurrences_per_year, series.currency)
             .exchange_to(family.currency)
      rescue Money::ConversionError
        nil
      end

      # A subscription whose last matched charge is further back than its own
      # cadence explains, and which has existed long enough to have been
      # charged since: likely cancelled with the bank already, still listed.
      def no_recent_payment?(series)
        cycle_days = 365.25 / series.schedule.occurrences_per_year
        silent_for = cycle_days * SILENT_CYCLES
        series.created_at.to_date < as_of - silent_for && series.last_occurrence_date < as_of - silent_for
      end

      def monthly_in_family_currency(series)
        series.monthly_equivalent_amount.abs.exchange_to(family.currency)
      rescue Money::ConversionError
        nil
      end

      def sum(amounts)
        amounts.reduce(Money.new(0, family.currency), :+)
      end
  end
end
