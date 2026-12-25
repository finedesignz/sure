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

  private
    # A merge destroys the pending transaction, so what hangs off it moves to the
    # posted one. A reimbursement already on the posted one wins.
    def carry_over_followups(from:, to:)
      TransactionQuestion.where(transaction_id: from.id).update_all(transaction_id: to.id, updated_at: Time.current)

      unless TransactionReimbursement.exists?(transaction_id: to.id)
        TransactionReimbursement.where(transaction_id: from.id).update_all(transaction_id: to.id, updated_at: Time.current)
      end

      # Destroying `from` must not reach the rows that just moved.
      from.association(:reimbursement).reset
      from.association(:questions).reset
    end
end
