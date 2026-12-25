# A transaction the family expects to be paid back for, until reimbursed_on is set.
class TransactionReimbursement < ApplicationRecord
  include TransactionFollowup

  OWED_BY_MAX_LENGTH = 100

  normalizes :owed_by, with: ->(value) { value.strip.presence }

  validates :transaction_id, uniqueness: true
  validates :owed_by, length: { maximum: OWED_BY_MAX_LENGTH }

  scope :unpaid, -> { where(reimbursed_on: nil) }
  scope :paid, -> { where.not(reimbursed_on: nil) }

  # A split parent's parts carry its amount. Once any part is flagged, the parts
  # say what is owed and the parent's own flag no longer counts.
  scope :counted, -> {
    where(<<~SQL.squish)
      NOT EXISTS (
        SELECT 1 FROM entries parents
        INNER JOIN entries parts ON parts.parent_entry_id = parents.id AND parts.entryable_type = 'Transaction'
        INNER JOIN transaction_reimbursements flagged_parts ON flagged_parts.transaction_id = parts.entryable_id
        WHERE parents.entryable_type = 'Transaction'
          AND parents.entryable_id = transaction_reimbursements.transaction_id
      )
    SQL
  }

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
end
