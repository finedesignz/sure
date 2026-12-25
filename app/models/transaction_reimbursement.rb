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
  # into income or a transfer is owed nothing.
  scope :owed, -> {
    unpaid.joins(txn: :entry)
      .where("entries.amount > 0")
      .where("transactions.kind NOT IN (?)", Transaction::TRANSFER_KINDS)
  }

  after_create :release_split_parent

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

  private
    # A split's parts carry its amount, so flagging one replaces the unpaid flag
    # on the whole.
    def release_split_parent
      parent = txn.entry&.parent_entry
      self.class.unpaid.where(transaction_id: parent.entryable_id).delete_all if parent
    end
end
