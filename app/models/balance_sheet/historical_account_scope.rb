class BalanceSheet::HistoricalAccountScope
  def initialize(family, user: nil)
    @family = family
    @user = user
  end

  # The last date each disabled account in `accounts` still counts for: the
  # day before it was disabled (or before it was last updated, when
  # disabled_at is unset). One definition for every historical series -- net
  # worth and the investment statement's -- so a closed account leaves both
  # charts on the same day.
  def self.active_until_dates(accounts)
    accounts.each_with_object({}) do |account, dates|
      next unless account.disabled?

      disabled_on = (account.disabled_at || account.updated_at).to_date
      dates[account.id] = disabled_on - 1.day
    end
  end

  # Cache key part for a series charted from `accounts`: which accounts, their
  # type (which sets the breakdown's groups), and the last day each closed one
  # still counts. It is read from the rows the series uses, so an account
  # changed after they were loaded does not file the old figures under the key
  # a later request computes.
  def self.digest(accounts)
    active_until = active_until_dates(accounts)
    entries = accounts.map { |account| "#{account.id}:#{account.accountable_type}:#{active_until[account.id]}" }

    Digest::SHA256.hexdigest(entries.sort.join(","))
  end

  def account_ids
    relation.pluck(:id)
  end

  def relation
    scope = family.accounts.historical.included_in_reports
    user.present? ? scope.included_in_finances_for(user) : scope
  end

  private
    attr_reader :family, :user
end
