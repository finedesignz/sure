# A transaction the family expects to be paid back for, until reimbursed_on is set.
class TransactionReimbursement < ApplicationRecord
  include TransactionFollowup

  OWED_BY_MAX_LENGTH = 100

  normalizes :owed_by, with: ->(value) { value.strip.presence }

  validates :transaction_id, uniqueness: true
  validates :owed_by, length: { maximum: OWED_BY_MAX_LENGTH }

  scope :unpaid, -> { where(reimbursed_on: nil) }
  scope :paid, -> { where.not(reimbursed_on: nil) }

  # Unpaid and still money going out: a flag left on a transaction since turned
  # into income or a transfer is owed nothing. A split's parts carry its amount,
  # so once any part is flagged the flag on the whole stops counting.
  scope :owed, -> {
    unpaid.joins(txn: :entry)
      .where("entries.amount > 0")
      .where("transactions.kind NOT IN (?)", Transaction::TRANSFER_KINDS)
      .where(<<~SQL.squish)
        NOT EXISTS (
          SELECT 1 FROM entries parts
          INNER JOIN transaction_reimbursements flagged_parts ON flagged_parts.transaction_id = parts.entryable_id
          WHERE parts.parent_entry_id = entries.id AND parts.entryable_type = 'Transaction'
        )
      SQL
  }

  # Set by imports, which restore rows exactly as they were exported.
  attr_accessor :restoring

  after_save :release_split_parent, if: -> { paid? && !restoring }

  # An ISO date as a date field sends it, or nil.
  def self.parse_date(value)
    text = value.to_s
    Date.iso8601(text) if text.match?(/\A\d{4}-\d{2}-\d{2}\z/)
  rescue Date::Error
    nil
  end

  # Money per currency. Amounts in different currencies are never added together.
  def self.totals(reimbursements)
    reimbursements.map { |reimbursement| reimbursement.entry.amount_money }
      .group_by { |money| money.currency.iso_code }
      .sort
      .map { |_currency, amounts| amounts.sum }
  end

  def paid?
    reimbursed_on.present?
  end

  private
    # Once a part is paid back the whole can't be owed again, even if the split
    # is later removed. Until then its flag is kept, so unflagging the part
    # brings it back.
    def release_split_parent
      parent = txn.entry&.parent_entry
      self.class.unpaid.where(transaction_id: parent.entryable_id).delete_all if parent
    end
end
