# What is still owed on a transaction: a pay-back the family is waiting for, and
# questions about it that nobody has answered yet.
module Transaction::Followups
  extend ActiveSupport::Concern

  included do
    has_one :reimbursement, class_name: "TransactionReimbursement", inverse_of: :txn, dependent: :delete
    has_many :questions, -> { order(:created_at, :id) }, class_name: "TransactionQuestion", inverse_of: :txn, dependent: :delete_all
  end

  # Only money going out can be owed back.
  def reimbursable_expense?
    entry.amount.positive? && !transfer? && !entry.split_parent?
  end

  # Reconciliation can retain the excluded pending entry, so move or consume
  # its reimbursement as well as its questions. Posted values win conflicts.
  def carry_over_followups(from:, to:)
    TransactionQuestion.where(transaction_id: from.id).update_all(transaction_id: to.id, updated_at: Time.current)

    pending = TransactionReimbursement.find_by(transaction_id: from.id)
    posted = TransactionReimbursement.find_by(transaction_id: to.id)
    if pending && posted
      posted.update!(
        owed_by: posted.owed_by.presence || pending.owed_by,
        reimbursed_on: posted.reimbursed_on || pending.reimbursed_on
      )
      pending.destroy!
    elsif pending
      pending.update!(transaction_id: to.id)
    end

    # Destroying `from` must not reach the rows that just moved.
    [ from, to ].each do |transaction|
      transaction.association(:reimbursement).reset
      transaction.association(:questions).reset
    end
  end
end
