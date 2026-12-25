# Works out which Sure transactions are ready for QuickBooks, and why the rest wait.
#
# Sure never changes what it has sent, so anything still likely to change waits:
# entries added within the last day (imports, transfer matching and rules are
# still settling), suggested transfers nobody has confirmed and, unless the
# member says otherwise, transactions without a category.
class QuickbooksItem::Planner
  SETTLE_PERIOD = 1.day
  WAITING_REASONS = %i[settling transfer_to_review uncategorized foreign_currency split_changed].freeze

  def initialize(item)
    @item = item
  end

  # @return [Array<QuickbooksItem::Document>] oldest first
  def documents(limit: nil)
    ready = plan.fetch(:ready)
    (limit ? ready.first(limit) : ready).map { |draft| build(draft) }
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
    Draft = Data.define(:entry, :other_entry, :destination)
    private_constant :Draft

    attr_reader :item

    def plan
      @plan ||= begin
        ready = []
        waiting = Hash.new(0)

        candidates.each do |entry|
          outcome = classify(entry)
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
        entries = Entry
          .where(account_id: enabled_account_ids, entryable_type: "Transaction", excluded: false)
          .where(date: item.start_date..Date.current)
          .where.not(id: item.posting_entries.select(:entry_id))
          .excluding_pending
          .excluding_split_parents
          .includes(:account)
          .preload(entryable: [ :merchant, { category: :parent },
                                { transfer_as_inflow: { outflow_transaction: { entry: :account } },
                                  transfer_as_outflow: { inflow_transaction: { entry: :account } } } ])
          .order(:date, :created_at, :id)
          .to_a
        entries.reject { |entry| amount_of(entry).zero? }
      end
    end

    # A Draft when ready, a reason when waiting, nil when the other leg of the
    # transfer sends it.
    def classify(entry)
      return :foreign_currency if entry.currency != item.currency
      return :split_changed if split_changed?(entry)
      return :settling if settling?(entry)

      transaction = entry.entryable
      transfer = transaction.transfer
      return classify_transfer(entry, transfer) if transfer
      # A transfer kind without a match is one leg on its own: it has no
      # category to wait for.
      return Draft.new(entry: entry, other_entry: nil, destination: :clearing) if one_sided_transfer?(transaction)
      return :uncategorized if transaction.category.nil? && !item.send_uncategorized?

      Draft.new(entry: entry, other_entry: nil, destination: transaction.category || :uncategorized)
    end

    def classify_transfer(entry, transfer)
      return :transfer_to_review unless transfer.confirmed?

      outflow = transfer.outflow_transaction_id == entry.entryable_id
      other = (outflow ? transfer.inflow_transaction : transfer.outflow_transaction)&.entry
      return Draft.new(entry: entry, other_entry: nil, destination: :clearing) unless sent_together?(entry, other)
      return :split_changed if split_changed?(other)
      return :settling if settling?(other) || other.entryable.pending? || other.date > Date.current

      Draft.new(entry: entry, other_entry: other, destination: :account) if outflow
    end

    # Whether one posting can carry both legs. Otherwise each leg is posted on
    # its own against the clearing account, whichever goes first.
    def sent_together?(entry, other)
      other.present? &&
        enabled_account_ids.include?(other.account_id) &&
        !other.excluded? &&
        other.date >= item.start_date &&
        other.currency == entry.currency &&
        amount_of(other) == amount_of(entry) &&
        !claimed_counterparts.include?(other.id)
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
      @roots ||= candidates.map { |entry| entry.parent_entry_id || entry.id }.uniq
    end

    def claimed_counterparts
      @claimed_counterparts ||= begin
        ids = candidates.flat_map do |entry|
          transfer = entry.entryable.transfer
          [ transfer&.inflow_transaction&.entry&.id, transfer&.outflow_transaction&.entry&.id ]
        end
        item.posting_entries.where(entry_id: ids.compact).pluck(:entry_id).to_set
      end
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
      case draft.destination
      when :account then chart.for_account(draft.other_entry.account)
      when :clearing then chart.transfer_clearing
      when :uncategorized then chart.uncategorized(outflow: draft.entry.amount.positive?)
      else chart.for_category(draft.destination)
      end
    end

    def chart
      @chart ||= item.chart
    end

    def amount_of(entry)
      entry.amount.abs.round(2)
    end
end
