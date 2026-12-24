# Counts what would make a period's books harder to hand to an accountant:
# transactions without a category, bank transactions still pending, entries in
# a currency other than the family's, and transfer matches nobody confirmed.
#
# It looks only at accounts the member can open, that reports include and that
# are not pending deletion, the same accounts the QuickBooks export reads, so a
# count here is a count of rows that export would carry or skip. Excluded
# entries and the parents of split transactions are never counted; the parts of
# a split are.
class BooksReadiness
  Check = Data.define(:key, :count) do
    def clear?
      count.zero?
    end
  end

  KEYS = %i[uncategorized pending foreign_currency unconfirmed_transfers].freeze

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
      @accounts ||= family.accounts
        .accessible_by(user)
        .historical
        .included_in_reports
    end

    # Posted and pending transactions of those accounts in the period.
    def period_entries
      Entry
        .where(account_id: accounts.select(:id), entryable_type: "Transaction", excluded: false)
        .where(date: start_date..end_date)
        .excluding_split_parents
    end

    def uncategorized_count
      period_entries.excluding_pending.uncategorized_transactions.count
    end

    def pending_count
      period_entries.pending.count
    end

    def foreign_currency_count
      period_entries.excluding_pending.where.not(currency: family.currency).count
    end

    # A pending match leaves both legs as ordinary transactions until it is
    # confirmed, so the outflow leg's date decides the period, as it does when
    # the export books a transfer.
    def unconfirmed_transfers_count
      accessible_transaction_ids = Transaction
        .where(id: Entry.where(account_id: accounts.select(:id), entryable_type: "Transaction").select(:entryable_id))
        .select(:id)

      Transfer.pending
        .where(inflow_transaction_id: accessible_transaction_ids, outflow_transaction_id: accessible_transaction_ids)
        .joins(outflow_transaction: :entry)
        .where(entries: { date: start_date..end_date })
        .count
    end
end
