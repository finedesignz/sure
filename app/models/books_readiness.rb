# Counts what would make a period's books harder to hand to an accountant:
# transactions without a category, bank transactions still pending, entries in
# a currency other than the family's, and transfer matches nobody confirmed.
#
# It looks only at the accounts in the member's own reports. Excluded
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

    # A match belongs to the period its outflow leg is dated in, so one that
    # straddles two periods is counted once.
    def unconfirmed_transfers_count
      accessible_transaction_ids = Transaction
        .where(id: Entry.where(account_id: accounts.select(:id), entryable_type: "Transaction", excluded: false).select(:entryable_id))
        .select(:id)

      Transfer.pending
        .where(inflow_transaction_id: accessible_transaction_ids, outflow_transaction_id: accessible_transaction_ids)
        .joins(outflow_transaction: :entry)
        .where(entries: { date: start_date..end_date })
        .count
    end
end
