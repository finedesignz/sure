# One transaction Sure has sent, or is sending, to QuickBooks.
#
#   sending  - handed to QuickBooks at least once, or about to be, and not
#              answered yet. QuickBooks may already hold it, so it is only ever
#              repeated as the same request under the same request_id.
#   sent     - QuickBooks confirmed it.
#   rejected - QuickBooks refused it, so it holds nothing. Retrying starts over.
class QuickbooksPosting < ApplicationRecord
  KINDS = %w[expense deposit charge card_credit transfer].freeze

  belongs_to :quickbooks_item
  has_many :posting_entries, class_name: "QuickbooksPostingEntry", dependent: :delete_all

  enum :status, { sending: "sending", sent: "sent", rejected: "rejected" }, default: :sending

  validates :kind, inclusion: { in: KINDS }

  scope :due, ->(now = Time.current) { sending.where("next_attempt_at IS NULL OR next_attempt_at <= ?", now) }
  scope :unconfirmed, -> { sending.where("attempts > 0") }
  # Postings only a person can move on: refused, or repeated to no avail.
  scope :needs_attention, -> {
    rejected.or(sending.where(attempts: QuickbooksItem::Outbox::MAX_ATTEMPTS..))
  }
  scope :recent, -> { order(created_at: :desc, id: :desc) }

  # Sent postings whose Sure entry was deleted, excluded, split, or given a
  # different amount, date, account or category since. Sure never rewrites what
  # QuickBooks holds, so these are shown for a person to settle.
  scope :changed_since_sent, -> {
    sent.where(<<~SQL.squish)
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
            OR transactions.category_id IS DISTINCT FROM claim.category_id)
      )
    SQL
  }

  def account_mapping
    mapping_for("account_key")
  end

  def counter_mapping
    mapping_for("counter_key")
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
