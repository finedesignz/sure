# Works out which Sure transactions are ready for QuickBooks, and why the rest wait.
#
# Sure never changes what it has sent, so anything still likely to change waits:
# entries added within the last day (imports, transfer matching and rules are
# still settling), suggested transfers nobody has confirmed and, unless the
# member says otherwise, transactions without a category.
class QuickbooksItem::Planner
  SETTLE_PERIOD = 1.day
  # The names Sure gives the sides of a transfer it makes, and their fees.
  TRANSFER_NAME = /\A(?:Transfer fee — )?(?:Transfer|Payment) (?:to|from) (?<account>.+)\z/

  # @param only [Array<String>, nil] look at these entries alone
  # @param replacing [QuickbooksPosting, nil] plan as if it had not claimed
  #   its entries
  def initialize(item, only: nil, replacing: nil)
    @item = item
    @only = only
    @replacing = replacing
  end

  # @return [Array<QuickbooksItem::Document>] oldest first
  def documents
    plan.fetch(:ready).map { |draft| build(draft) }
  end

  # The entry each document would be built from.
  def ready_entry_ids
    plan.fetch(:ready).map { |draft| draft.entry.id }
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

  # Transactions in reach of this connection that no posting covers yet.
  def unclaimed_entries
    Entry
      .where(account_id: enabled_account_ids, entryable_type: "Transaction", excluded: false)
      .where(date: item.start_date..Date.current)
      .where.not(id: company_claims.select(:entry_id))
      .excluding_pending
      .excluding_split_parents
      .order(:date, :created_at, :id)
  end

  private
    # `counter_key` is the key of the mapping the other side posts to, and
    # `record` the category or account it stands for, if any.
    Draft = Data.define(:entry, :other_entry, :counter_key, :record, :transfer_leg)
    Claim = Data.define(:status, :kind, :counter_key, :amount, :account_id)
    private_constant :Draft, :Claim

    attr_reader :item, :only, :replacing

    def company_claims
      replacing ? item.company_posting_entries.where.not(quickbooks_posting_id: replacing.id) : item.company_posting_entries
    end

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

    # A Draft when ready, a reason when waiting, nil when the other leg of the
    # transfer sends it.
    def classify(entry)
      return :foreign_currency if entry.currency != item.currency
      return :split_changed if split_changed?(entry)
      return :sent_elsewhere if sent_elsewhere?(entry)
      return :settling if settling?(entry)

      transaction = entry.entryable
      transfer = transaction.transfer
      return classify_transfer(entry, transfer) if transfer
      # A transfer kind without a match is one leg on its own: it has no
      # category to wait for.
      return draft(entry, QuickbooksMapping::TRANSFER_CLEARING, transfer_leg: true) if one_sided_transfer?(transaction)
      return draft(entry, QuickbooksMapping.key_for(transaction.category), record: transaction.category) if transaction.category
      return :uncategorized unless item.send_uncategorized?

      draft(entry, entry.amount.positive? ? QuickbooksMapping::UNCATEGORIZED_EXPENSE : QuickbooksMapping::UNCATEGORIZED_INCOME)
    end

    def classify_transfer(entry, transfer)
      return :transfer_to_review unless transfer.confirmed?

      outflow = transfer.outflow_transaction_id == entry.entryable_id
      other = (outflow ? transfer.inflow_transaction : transfer.outflow_transaction)&.entry
      return :split_changed if other && split_changed?(other)
      return :transfer_sent_elsewhere if other && sent_elsewhere?(other)
      # Sure matches only equal amounts, so one side was edited since.
      return :transfer_changed if other && other.currency == entry.currency && amount_of(other) != amount_of(entry)
      return classify_second_leg(entry, other, claims[other.id]) if other && claims.key?(other.id)
      return draft(entry, QuickbooksMapping::TRANSFER_CLEARING, transfer_leg: true) unless sent_together?(entry, other)
      return :settling if settling?(other) || other.entryable.pending? || other.date > Date.current

      draft(entry, QuickbooksMapping.key_for(other.account), record: other.account, other_entry: other, transfer_leg: true) if outflow
    end

    # The first leg was sent on its own, perhaps before the transfer was matched.
    # Posting this one to the same place cancels it out there, unless the first has
    # been edited since.
    def classify_second_leg(entry, other, claim)
      # QuickBooks holds nothing to cancel out.
      return :transfer_refused if claim.status == "rejected"
      return :transfer_unconfirmed if claim.status == "sending"
      return :transfer_changed if claim.kind == "transfer" || !chart.known?(claim.counter_key)
      return :transfer_changed if claim.amount != other.amount || claim.account_id != other.account_id

      draft(entry, claim.counter_key, transfer_leg: true)
    end

    def draft(entry, counter_key, record: nil, other_entry: nil, transfer_leg: false)
      Draft.new(entry: entry, other_entry: other_entry, counter_key: counter_key, record: record, transfer_leg: transfer_leg)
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
        other.currency == entry.currency
    end

    def one_sided_transfer?(transaction)
      transaction.category.nil? && Transaction::UNCATEGORIZED_EXCLUDED_KINDS.include?(transaction.kind)
    end

    def settling?(entry)
      entry.created_at > SETTLE_PERIOD.ago
    end

    def sent_elsewhere?(entry)
      @sent_elsewhere_ids ||= QuickbooksItem::ReturnedEntries.new(item).sent_elsewhere_ids
      @sent_elsewhere_ids.include?(entry.parent_entry_id || entry.id)
    end

    # QuickBooks already holds this money under a different split of it: the
    # whole transaction before it was split, or parts that no longer exist.
    def split_changed?(entry)
      root = entry.parent_entry_id || entry.id
      claimed = claimed_by_root[root]
      return false if claimed.blank?

      (claimed - (current_parts[root] || [ root ])).any?
    end

    def claimed_by_root
      @claimed_by_root ||= company_claims.joins(:quickbooks_posting)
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
      @claims ||= company_claims.joins(:quickbooks_posting).where(entry_id: transfer_legs.map(&:id))
        .pluck(:entry_id, "quickbooks_postings.status", "quickbooks_postings.kind", Arel.sql("quickbooks_postings.document ->> 'counter_key'"), :amount, :account_id)
        .to_h { |entry_id, *claim| [ entry_id, Claim.new(*claim) ] }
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
        memo: memo_for(entry),
        entries: [ entry, draft.other_entry ].compact,
        transfer_leg: draft.transfer_leg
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

    # A transfer is named after its other account, which may be one the sender
    # can't open. Such a name stays out of QuickBooks. The account may have been
    # renamed since, so the other side counts as well as the name. A bank's own
    # wording reads much the same, and is kept unless one of those says so.
    def memo_for(entry)
      named = entry.name[TRANSFER_NAME, :account]
      return entry.name unless named

      hidden = hidden_account_names.include?(named) || hidden_account?(linked_account_of(entry.entryable))
      # A rejected match was a transfer only if Sure named it as one.
      hidden ||= entry.source.blank? && entry.external_id.blank? && hidden_account?(rejected_account_of(entry.entryable))
      hidden ? I18n.t("quickbooks_items.private_transfer") : entry.name
    end

    def hidden_account?(account)
      account.present? && !readable_account_ids.include?(account.id)
    end

    # The other side of its transfer, or for a fee, of the transfer it belongs to.
    def linked_account_of(transaction)
      transfer = transaction.transfer || (transaction.transfer_id && Transfer.find_by(id: transaction.transfer_id))
      transfer && other_account_of(transaction, transfer)
    end

    def rejected_account_of(transaction)
      match = RejectedTransfer.where(inflow_transaction_id: transaction.id)
        .or(RejectedTransfer.where(outflow_transaction_id: transaction.id)).order(:created_at).last
      match && other_account_of(transaction, match)
    end

    # A fee is neither side: it sits in one side's account and names the other's.
    def other_account_of(transaction, pair)
      ids = [ pair.inflow_transaction_id, pair.outflow_transaction_id ] - [ transaction.id ]
      entries = Entry.where(entryable_type: "Transaction", entryable_id: ids).includes(:account).to_a
      other = entries.one? ? entries.first : entries.find { |side| side.account_id != transaction.entry.account_id }
      other&.account
    end

    def readable_account_ids
      @readable_account_ids ||= item.family.accounts.accessible_by(item.sender).pluck(:id).to_set
    end

    def hidden_account_names
      @hidden_account_names ||= item.family.accounts.where.not(id: readable_account_ids).pluck(:name).to_set
    end

    def chart
      @chart ||= item.chart
    end

    def amount_of(entry)
      entry.amount.abs.round(2)
    end
end
