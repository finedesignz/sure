# Counts what would make a period's books harder to hand to an accountant:
# transactions without a category, bank transactions still pending, entries in
# a currency other than the family's, and transfer matches nobody confirmed.
#
# It looks only at the accounts of accounts_for. Excluded
# entries and the parents of split transactions are never counted; the parts of
# a split are.
class BooksReadiness
  Check = Data.define(:key, :count) do
    def clear?
      count.zero?
    end
  end

  KEYS = %i[uncategorized pending foreign_currency unconfirmed_transfers].freeze

  # The accounts in the member's reports: not left out of them, for everyone or
  # by the member's own choice for a shared account. A disabled account's
  # history still counts.
  def self.accounts_for(user)
    user.family.accounts.historical.included_in_reports.included_in_finances_for(user)
  end

  # Four-digit years. The database rejects dates far outside them.
  READABLE_YEARS = 1000..9999

  # The period in request parameters, by default this year up to today; nil when
  # it ends before it starts.
  # @return [Hash, nil] { start_date:, end_date: }
  def self.period_from(params)
    start_date = readable_date(params[:start_date]) || Date.current.beginning_of_year
    end_date = readable_date(params[:end_date]) || Date.current

    { start_date: start_date, end_date: end_date } if start_date <= end_date
  end

  def self.readable_date(value)
    return unless value.is_a?(String)

    date = Date.iso8601(value)
    date if READABLE_YEARS.cover?(date.year)
  rescue ArgumentError # Date::Error, or a string too long to parse
    nil
  end
  private_class_method :readable_date

  attr_reader :start_date, :end_date

  def initialize(family, user:, start_date:, end_date:)
    @family = family
    @user = user
    @start_date = start_date
    @end_date = end_date
  end

  def checks
    @checks ||= KEYS.map { |key| Check.new(key: key, count: send(:"#{key}_count")) }
  end

  def ready?
    checks.all?(&:clear?)
  end

  # Matches nobody confirmed with a leg counted in the period: that leg is
  # ordinary spending or income in the period's reports whatever the other leg's
  # date or account is. Both accounts must be open to the member, who could not
  # settle the match otherwise.
  def unconfirmed_transfers
    counted = period_entries.select(:entryable_id)
    accessible = Entry
      .where(account_id: family.accounts.accessible_by(user).select(:id), entryable_type: "Transaction")
      .select(:entryable_id)

    Transfer.pending
      .where(inflow_transaction_id: accessible, outflow_transaction_id: accessible)
      .merge(Transfer.where(inflow_transaction_id: counted).or(Transfer.where(outflow_transaction_id: counted)))
  end

  private
    attr_reader :family, :user

    def accounts
      @accounts ||= self.class.accounts_for(user)
    end

    # Posted and pending transactions of those accounts in the period.
    def period_entries
      Entry
        .where(account_id: accounts.select(:id), entryable_type: "Transaction", excluded: false)
        .where(date: start_date..end_date)
        .excluding_split_parents
    end

    # The transaction list's Uncategorized filter: the legs of a transfer have
    # nothing to categorize.
    def uncategorized_count
      period_entries.excluding_pending
        .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
        .where(transactions: { category_id: nil })
        .where.not(transactions: { kind: Transaction::UNCATEGORIZED_EXCLUDED_KINDS })
        .count
    end

    def pending_count
      period_entries.pending.count
    end

    def foreign_currency_count
      period_entries.excluding_pending.where.not(currency: family.currency).count
    end

    def unconfirmed_transfers_count
      unconfirmed_transfers.count
    end
end
