# The double-entry lines a family's books amount to, ready for QuickBooks.
#
# Each transaction moves money between the Sure account it sits in and one
# other ledger account: its category, or the other side of a confirmed
# transfer. Sure stores outflows as positive amounts.
#
# Only settled entries of the chosen accounts count: posted by the bank, not
# excluded, in the family's currency and dated from the first day up to today.
# Split parents are left out; their parts are lines of their own. A sent line is
# never edited afterwards, so entries still missing a decision are held back
# and reported as waiting: an unconfirmed transfer match, and, unless the
# connection sends them, a transaction without a category.
class Quickbooks::Ledger
  Line = Data.define(:entry, :counterpart_entry, :source_key, :other_key, :cents, :kind) do
    def date = entry.date
    def amount = BigDecimal(cents.abs) / 100

    # The money this line moves, one leg per Sure entry behind it, in the form
    # a posting keeps.
    def legs
      [ entry, counterpart_entry ].compact.map do |leg|
        { "entry_id" => leg.id, "parent_id" => leg.parent_entry_id, "date" => leg.date.iso8601, "cents" => (leg.amount * 100).round.to_i }
      end
    end

    # Whether the other side is an account the member cannot open.
    def undisclosed? = other_key == TRANSFERS

    # What a posting has to keep saying to still match Sure.
    def digest
      Digest::SHA256.hexdigest([ date.iso8601, source_key, other_key, cents, kind ].join("|"))
    end
  end

  UNCATEGORIZED_EXPENSE = "uncategorized_expense".freeze
  UNCATEGORIZED_INCOME = "uncategorized_income".freeze
  TRANSFERS = "transfers".freeze

  def initialize(connection)
    @connection = connection
  end

  def lines
    build
    @lines
  end

  # Entries held back until the user decides, by reason.
  def waiting
    build
    @waiting
  end

  private
    attr_reader :connection

    delegate :family, to: :connection

    def build
      return if @lines

      @waiting = { uncategorized: 0, unconfirmed_transfer: 0, foreign_currency: 0 }
      @lines = entries.filter_map { |entry| line_for(entry) }
    end

    def entries
      Entry
        .where(account_id: account_ids.to_a, entryable_type: "Transaction", excluded: false)
        .where(date: connection.start_on..Date.current)
        .excluding_pending
        .excluding_split_parents
        .preload(:account, entryable: [ :merchant, { transfer_as_inflow: { outflow_transaction: :entry }, transfer_as_outflow: { inflow_transaction: :entry } } ])
        .order(:date, :created_at, :id)
    end

    def account_ids
      @account_ids ||= connection.sent_accounts.pluck(:id).to_set
    end

    # Accounts whose existence may show in QuickBooks as the other side of a
    # transfer.
    def visible_account_ids
      @visible_account_ids ||= family.accounts.accessible_by(connection.user).pluck(:id).to_set
    end

    def line_for(entry)
      return hold(:foreign_currency) unless entry.currency == family.currency

      transaction = entry.entryable
      transfer = transaction.transfer
      return hold(:unconfirmed_transfer) if transfer&.pending?

      counterpart = counterpart_entry(transaction, transfer)
      # A transfer between two sent accounts is one line, from its outflow leg.
      return if counterpart && transfer.inflow_transaction_id == transaction.id && sent?(counterpart)

      cents = (entry.amount * 100).round.to_i
      return if cents.zero?

      other_key = counterpart || transfer ? transfer_key(counterpart) : category_key(transaction, cents)
      return hold(:uncategorized) if other_key.nil?

      Line.new(
        entry: entry,
        counterpart_entry: counterpart,
        source_key: "account:#{entry.account_id}",
        other_key: other_key,
        cents: cents,
        kind: kind_for(entry, transfer, counterpart)
      )
    end

    def hold(reason)
      @waiting[reason] += 1
      nil
    end

    def counterpart_entry(transaction, transfer)
      return unless transfer

      (transfer.inflow_transaction_id == transaction.id ? transfer.outflow_transaction : transfer.inflow_transaction)&.entry
    end

    # Whether the other leg books the transfer itself.
    def sent?(entry)
      account_ids.include?(entry.account_id) && !entry.excluded? && entry.currency == family.currency &&
        entry.date.between?(connection.start_on, Date.current) && !entry.entryable.pending? && (entry.amount * 100).round.nonzero?
    end

    # An account the member cannot open is booked against one clearing account,
    # so its name is never disclosed.
    def transfer_key(counterpart)
      counterpart && visible_account_ids.include?(counterpart.account_id) ? "account:#{counterpart.account_id}" : TRANSFERS
    end

    def category_key(transaction, cents)
      return "category:#{transaction.category_id}" if transaction.category_id
      return unless connection.send_uncategorized?

      cents.positive? ? UNCATEGORIZED_EXPENSE : UNCATEGORIZED_INCOME
    end

    # QuickBooks' own transfer form takes two asset accounts; a card payment or
    # a loan is a journal entry.
    def kind_for(entry, transfer, counterpart)
      if transfer
        both_cash = entry.account.depository? && counterpart && visible_account_ids.include?(counterpart.account_id) && counterpart.account.depository?
        return both_cash ? :transfer : :journal
      end

      if entry.account.credit_card?
        entry.amount.positive? ? :card_charge : :card_credit
      else
        entry.amount.positive? ? :expense : :deposit
      end
    end
end
