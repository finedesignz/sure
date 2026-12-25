# Works out which Sure transactions are ready for QuickBooks, and why the rest wait.
#
# Sure never changes what it has sent, so anything still likely to change waits:
# entries added within the last day (imports, transfer matching and rules are
# still settling), suggested transfers nobody has confirmed and, unless the
# member says otherwise, transactions without a category.
class QuickbooksItem::Planner
  SETTLE_PERIOD = 1.day

  # @param only [Array<String>, nil] look at these entries alone
  def initialize(item, only: nil)
    @item = item
    @only = only
  end

  # @return [Array<QuickbooksItem::Document>] oldest first
  def documents
    plan.fetch(:ready).map { |draft| build(draft) }
  end

  # The entry each document would be built from.
  def ready_entry_ids(limit:)
    plan.fetch(:ready).first(limit).map { |draft| draft.entry.id }
  end

  def ready_count
    plan.fetch(:ready).size
  end

  # @return [Hash] reason => number of transactions waiting for it
  def waiting
    plan.fetch(:waiting)
  end

  # Categories of every transaction not sent yet, whether or not it is ready.
  def categories
    candidates.filter_map { |entry| entry.entryable.category }.uniq
  end

  private
    # `counter_key` is the key of the mapping the other side posts to, and
    # `record` the category or account it stands for, if any.
    Draft = Data.define(:entry, :other_entry, :counter_key, :record)
    Claim = Data.define(:kind, :counter_key)
    private_constant :Draft, :Claim

    attr_reader :item, :only

    def plan
      @plan ||= begin
        ready = []
        waiting = Hash.new(0)

        candidates.each do |entry|
          outcome = classify(entry)
          outcome = :account_problem if outcome.is_a?(Draft) && account_problem?(outcome)
          case outcome
          when Draft then ready << outcome
          when Symbol then waiting[outcome] += 1
          end
        end

        { ready: ready, waiting: waiting }
      end
    end

    def candidates
      @candidates ||= begin
        entries = unclaimed_entries
          .includes(:account)
          .preload(entryable: [ :merchant, { category: :parent },
                                { transfer_as_inflow: { outflow_transaction: { entry: :account } },
                                  transfer_as_outflow: { inflow_transaction: { entry: :account } } } ])
        entries = entries.where(id: only) if only
        entries.reject { |entry| amount_of(entry).zero? }
      end
    end

    def unclaimed_entries
      Entry
        .where(account_id: enabled_account_ids, entryable_type: "Transaction", excluded: false)
        .where(date: item.start_date..Date.current)
        .where.not(id: item.posting_entries.select(:entry_id))
        .excluding_pending
        .excluding_split_parents
        .order(:date, :created_at, :id)
    end

    # A Draft when ready, a reason when waiting, nil when the other leg of the
    # transfer sends it.
    def classify(entry)
      return :foreign_currency if entry.currency != item.currency
      return :split_changed if split_changed?(entry)
      return :sent_before if sent_before_ids.include?(entry.id)
      return :settling if settling?(entry)

      transaction = entry.entryable
      transfer = transaction.transfer
      return classify_transfer(entry, transfer) if transfer
      # A transfer kind without a match is one leg on its own: it has no
      # category to wait for.
      return draft(entry, QuickbooksMapping::TRANSFER_CLEARING) if one_sided_transfer?(transaction)
      return draft(entry, QuickbooksMapping.key_for(transaction.category), record: transaction.category) if transaction.category
      return :uncategorized unless item.send_uncategorized?

      draft(entry, entry.amount.positive? ? QuickbooksMapping::UNCATEGORIZED_EXPENSE : QuickbooksMapping::UNCATEGORIZED_INCOME)
    end

    def classify_transfer(entry, transfer)
      return :transfer_to_review unless transfer.confirmed?

      outflow = transfer.outflow_transaction_id == entry.entryable_id
      other = (outflow ? transfer.inflow_transaction : transfer.outflow_transaction)&.entry
      return classify_second_leg(entry, claims[other.id]) if other && claims.key?(other.id)
      return draft(entry, QuickbooksMapping::TRANSFER_CLEARING) unless sent_together?(entry, other)
      return :split_changed if split_changed?(other)
      return :sent_before if sent_before_ids.include?(other.id)
      return :settling if settling?(other) || other.entryable.pending? || other.date > Date.current

      draft(entry, QuickbooksMapping.key_for(other.account), record: other.account, other_entry: other) if outflow
    end

    # The first leg was sent on its own, perhaps before the transfer was matched.
    # Posting this one to the same place cancels it out there.
    def classify_second_leg(entry, claim)
      return :transfer_changed if claim.kind == "transfer"

      draft(entry, claim.counter_key)
    end

    def draft(entry, counter_key, record: nil, other_entry: nil)
      Draft.new(entry: entry, other_entry: other_entry, counter_key: counter_key, record: record)
    end

    def account_problem?(draft)
      @problem_keys ||= item.mappings.where.not(problem: nil).pluck(:key).to_set
      [ QuickbooksMapping.key_for(draft.entry.account), draft.counter_key ].any? { |key| @problem_keys.include?(key) }
    end

    # Whether one posting can carry both legs. Otherwise each leg is posted on
    # its own against the clearing account, whichever goes first.
    def sent_together?(entry, other)
      other.present? &&
        enabled_account_ids.include?(other.account_id) &&
        !other.excluded? &&
        other.date >= item.start_date &&
        other.currency == entry.currency &&
        amount_of(other) == amount_of(entry)
    end

    def one_sided_transfer?(transaction)
      transaction.category.nil? && Transaction::UNCATEGORIZED_EXCLUDED_KINDS.include?(transaction.kind)
    end

    def settling?(entry)
      entry.created_at > SETTLE_PERIOD.ago
    end

    # QuickBooks already holds this money under a different split of it: the
    # whole transaction before it was split, or parts that no longer exist.
    def split_changed?(entry)
      root = entry.parent_entry_id || entry.id
      claimed = claimed_by_root[root]
      return false if claimed.blank?

      (claimed - (current_parts[root] || [ root ])).any?
    end

    # Entries that look like one already sent whose own entry is gone: an account
    # that was deleted and imported again comes back with new ids. Each sent entry
    # holds back one, so a second real one like it still goes.
    def sent_before_ids
      @sent_before_ids ||= begin
        gone = claims_without_entry
        candidates = gone.empty? ? [] : unclaimed_entries.where(date: gone.map(&:date).uniq).pluck(:id, :date, :amount, :account_id)

        candidates.filter_map do |id, date, amount, account_id|
          match = gone.index { |claim| claim.date == date && claim.amount == amount && account_id.in?([ claim.account_id, *any_account_for(claim) ]) }
          next unless match

          gone.delete_at(match)
          id
        end.to_set
      end
    end

    def claims_without_entry
      item.posting_entries.joins(:quickbooks_posting).where.not(quickbooks_postings: { status: "rejected" })
        .where("NOT EXISTS (SELECT 1 FROM entries WHERE entries.id = quickbooks_posting_entries.entry_id)")
        .order(:date, :id).to_a
    end

    # The account may be new as well, but only if the one it was sent for is gone.
    def any_account_for(claim)
      @known_account_ids ||= item.family.accounts.pluck(:id).to_set
      @known_account_ids.include?(claim.account_id) ? [] : enabled_account_ids
    end

    def claimed_by_root
      @claimed_by_root ||= item.posting_entries.joins(:quickbooks_posting)
        .where.not(quickbooks_postings: { status: "rejected" })
        .where(root_entry_id: roots)
        .pluck(:root_entry_id, :entry_id)
        .group_by(&:first).transform_values { |rows| rows.map(&:last) }
    end

    def current_parts
      @current_parts ||= Entry.where(parent_entry_id: roots).pluck(:parent_entry_id, :id)
        .group_by(&:first).transform_values { |rows| rows.map(&:last) }
    end

    def roots
      @roots ||= (candidates + transfer_legs).map { |entry| entry.parent_entry_id || entry.id }.uniq
    end

    def transfer_legs
      @transfer_legs ||= candidates.filter_map { |entry| entry.entryable.transfer }
        .flat_map { |transfer| [ transfer.inflow_transaction&.entry, transfer.outflow_transaction&.entry ] }.compact
    end

    # What the legs that were already sent were posted as, by entry id.
    def claims
      @claims ||= item.posting_entries.joins(:quickbooks_posting).where(entry_id: transfer_legs.map(&:id))
        .pluck(:entry_id, "quickbooks_postings.kind", Arel.sql("quickbooks_postings.document ->> 'counter_key'"))
        .to_h { |entry_id, kind, counter_key| [ entry_id, Claim.new(kind: kind, counter_key: counter_key) ] }
    end

    def enabled_account_ids
      @enabled_account_ids ||= item.enabled_account_ids.to_set
    end

    def build(draft)
      entry = draft.entry
      QuickbooksItem::Document.new(
        kind: kind_of(draft),
        date: entry.date,
        amount: amount_of(entry),
        currency: entry.currency,
        account: chart.for_account(entry.account),
        counter: counter_for(draft),
        payee: entry.entryable.merchant&.name,
        memo: entry.name,
        entries: [ entry, draft.other_entry ].compact
      )
    end

    def kind_of(draft)
      return "transfer" if draft.other_entry

      outflow = draft.entry.amount.positive?
      if draft.entry.account.accountable_type == "CreditCard"
        outflow ? "charge" : "card_credit"
      else
        outflow ? "expense" : "deposit"
      end
    end

    def counter_for(draft)
      case draft.record
      when Account then chart.for_account(draft.record)
      when Category then chart.for_category(draft.record)
      else chart.for_key(draft.counter_key)
      end
    end

    def chart
      @chart ||= item.chart
    end

    def amount_of(entry)
      entry.amount.abs.round(2)
    end
end
