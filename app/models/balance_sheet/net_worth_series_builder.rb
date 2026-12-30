class BalanceSheet::NetWorthSeriesBuilder
  # `accounts:` (an Account relation) narrows the series to a subset of what
  # the user (or, without one, the family) would otherwise get, e.g. the
  # insights feed's accounts every member may see.
  def initialize(family, user: nil, accounts: nil)
    @family = family
    @user = user
    @accounts = accounts
  end

  def net_worth_series(period: Period.last_30_days)
    Rails.cache.fetch(cache_key(period)) do
      builder = Balance::ChartSeriesBuilder.new(
        account_ids: historical_account_ids,
        account_active_until_dates: disabled_account_active_until_dates,
        currency: family.currency,
        period: period,
        favorable_direction: "up"
      )

      builder.balance_series
    end
  end

  private
    attr_reader :family, :user, :accounts

    def historical_accounts
      @historical_accounts ||= begin
        scope = historical_account_scope.relation
        scope = scope.where(id: accounts.select(:id)) if accounts
        scope.to_a
      end
    end

    def historical_account_ids
      @historical_account_ids ||= historical_accounts.map(&:id)
    end

    def disabled_account_active_until_dates
      @disabled_account_active_until_dates ||= BalanceSheet::HistoricalAccountScope.active_until_dates(historical_accounts)
    end

    def historical_account_scope
      @historical_account_scope ||= BalanceSheet::HistoricalAccountScope.new(family, user: user)
    end

    def cache_key(period)
      key = [
        "balance_sheet_net_worth_series_historical",
        ExchangeRate::CONVERSION_CACHE_VERSION,
        # A rate stored later can bring back an account the series left out.
        ExchangeRate.updated_at_version,
        user&.id,
        accounts_digest,
        period.start_date,
        period.end_date
      ].compact.join("_")

      family.build_cache_key(
        key,
        invalidate_on_data_updates: true
      )
    end

    # Names the accounts a member's or a narrowed series is built from. Removing
    # a share writes neither the account nor necessarily the newest share, so a
    # key built from timestamps would keep serving the removed account.
    def accounts_digest
      return nil unless user || accounts

      BalanceSheet::HistoricalAccountScope.digest(historical_accounts)
    end
end
