# One transaction Sure has sent, or is sending, to QuickBooks.
#
#   sending  - claimed, and once #handed_over? sent without an answer yet.
#              QuickBooks may then hold it, so it is only ever repeated as the
#              same request under the same request_id.
#   sent     - QuickBooks confirmed it.
#   rejected - QuickBooks refused it, so it holds nothing. Retrying starts over.
class QuickbooksPosting < ApplicationRecord
  KINDS = %w[expense deposit charge card_credit transfer].freeze

  belongs_to :quickbooks_item
  has_many :posting_entries, class_name: "QuickbooksPostingEntry", dependent: :delete_all

  enum :status, { sending: "sending", sent: "sent", rejected: "rejected" }, default: :sending

  validates :kind, inclusion: { in: KINDS }

  # Sent at least once without an answer. The saved request says so, not
  # `attempts`, which starts over when a member retries.
  scope :unanswered, -> { sending.where.not(request_body: nil) }
  scope :unsent, -> { sending.where(request_body: nil) }
  scope :due, ->(now = Time.current) { unanswered.where("next_attempt_at IS NULL OR next_attempt_at <= ?", now) }
  # Postings only a person can move on: refused, repeated to no avail, or parked.
  scope :needs_attention, -> {
    rejected.or(sending.where(attempts: QuickbooksItem::Outbox::MAX_ATTEMPTS..))
      .or(sending.where(error_code: [ QuickbooksItem::Outbox::PARKED, QuickbooksItem::Outbox::REPEAT_REFUSED ]))
  }
  scope :recent, -> { order(created_at: :desc, id: :desc) }

  # Sent postings whose Sure entry was deleted, excluded, split, or given a
  # different amount, date, account or category since, or whose transfer was
  # undone. Sure never rewrites what
  # QuickBooks holds, so these are shown for a person to settle.
  scope :changed_since_sent, -> { sent.outdated }

  # Postings that no longer say what their entries do.
  scope :outdated, -> {
    where(<<~SQL.squish, transfer_kinds: Transaction::TRANSFER_KINDS)
      EXISTS (
        SELECT 1 FROM quickbooks_posting_entries claim
        LEFT JOIN entries ON entries.id = claim.entry_id
        LEFT JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'
        WHERE claim.quickbooks_posting_id = quickbooks_postings.id
          AND (entries.id IS NULL
            OR entries.excluded
            OR entries.amount <> claim.amount
            OR entries.date <> claim.date
            OR entries.account_id <> claim.account_id
            OR (transactions.category_id IS DISTINCT FROM claim.category_id AND claim.relinked_at IS NULL)
            OR ((quickbooks_postings.document ->> 'transfer_leg')::boolean AND transactions.kind NOT IN (:transfer_kinds)
              AND NOT EXISTS (
                SELECT 1 FROM transfers
                WHERE transfers.status = 'confirmed' AND transactions.id IN (transfers.inflow_transaction_id, transfers.outflow_transaction_id)
              )))
      )
    SQL
  }

  # Sent postings whose entry was gone and seems to have come back under a new id.
  scope :relinked, -> { where(id: QuickbooksPostingEntry.where.not(relinked_at: nil).select(:quickbooks_posting_id)) }

  # Whether QuickBooks may hold it. Only a posting that was never handed over can
  # be dropped or refused on Sure's side.
  def handed_over?
    request_body.present?
  end

  # The mark a posting leaves in QuickBooks, as it stands in notes and memos.
  MARK = /\[Sure (\h{20})\]/

  # Whether a number, note or memo is the mark of a posting Sure knows.
  def self.marked?(texts)
    exists?(request_id: texts.compact.map { |text| text[MARK, 1] || text })
  end

  # QuickBooks answers a repeated request from memory, for a time it doesn't
  # publish, and a record someone has edited there can't be found again. So Sure
  # repeats one on its own only while it is fresh.
  def repeatable?
    repeat_until.nil? || repeat_until.future?
  end

  def account_mapping
    mapping_for("account_key")
  end

  def counter_mapping
    mapping_for("counter_key")
  end

  # Not a transfer leg that follows its other leg there.
  def uncategorized?
    !document["transfer_leg"] && document["counter_key"].in?([ QuickbooksMapping::UNCATEGORIZED_EXPENSE, QuickbooksMapping::UNCATEGORIZED_INCOME ])
  end

  def payee
    document["payee"]
  end

  def memo
    document["memo"]
  end

  private
    def mapping_for(field)
      quickbooks_item.mappings.find_by!(key: document.fetch(field))
    end
end
