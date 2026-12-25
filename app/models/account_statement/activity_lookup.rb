# frozen_string_literal: true

# What an account's own transactions add up to between two dates, in the sign
# convention of its balance: the figure a statement's closing minus opening
# balance has to equal when every transaction on the statement is in Sure.
#
# Uses the entries the balance calculation uses (no pending or split-parent
# entries, nothing dated after today). Transactions and trades both move cash;
# valuations are left out: they reset a balance rather than move it. Cash
# accounts only, and nil when any entry in the range is in another currency,
# since a statement figure cannot be tied to converted amounts to the cent.
class AccountStatement::ActivityLookup
  def initialize(account, statements)
    @account = account
    @statements = statements.to_a
  end

  # The signed movement from start_date through end_date, or nil when it cannot
  # be stated: a non-cash account, a range outside the statements this lookup
  # was built for, one that has not started yet, or entries in a currency other
  # than `currency`. No entries at all is a movement of zero, except on a
  # statement in another currency than the account's, which nothing ties to it.
  def movement(start_date, end_date, currency)
    return unless account.balance_type == :cash && start_date.present? && end_date.present?
    return unless window&.cover?(start_date) && window.cover?(end_date)
    return if start_date > Date.current

    in_range = sums_by_date_and_currency.select { |(date, _), _| date.between?(start_date, end_date) }
    return if in_range.keys.any? { |(_, entry_currency)| entry_currency != currency }
    return if in_range.empty? && currency != account.currency

    total = in_range.values.sum(0.to_d)
    account.asset? ? -total : total
  end

  private
    attr_reader :account, :statements

    # The dates the statements span; sums are only loaded for these.
    def window
      return @window if defined?(@window)

      dates = statements.flat_map { |statement| [ statement.period_start_on, statement.period_end_on ] }.compact
      @window = dates.any? ? dates.min..dates.max : nil
    end

    def sums_by_date_and_currency
      @sums_by_date_and_currency ||= if window
        account.entries
          .excluding_pending
          .excluding_split_parents
          .where(entryable_type: %w[Transaction Trade], date: window.begin..[ window.end, Date.current ].min)
          .group(:date, :currency)
          .sum(:amount)
      else
        {}
      end
    end
end
