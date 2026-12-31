# What the reimbursements and open questions pages show. The drawer loads the
# same, to redraw the page it was opened from.
module TransactionFollowupLists
  extend ActiveSupport::Concern

  PAID_LIMIT = 50
  ANSWERED_LIMIT = 50

  private
    def load_reimbursements_list
      scope = TransactionReimbursement.visible_to(Current.user).with_entry
      @unpaid = newest_first(scope.owed)
      @totals = TransactionReimbursement.totals(@unpaid)
      @paid = scope.paid.order(reimbursed_on: :desc, id: :desc).limit(PAID_LIMIT).to_a
      @settleable_ids = TransactionReimbursement.annotatable_by(Current.user).owed.pluck(:id).to_set
    end

    def load_questions_list
      scope = TransactionQuestion.visible_to(Current.user).with_entry
      @open = scope.open.order(:created_at, :id).to_a
      @answered = scope.answered.order(answered_at: :desc, id: :desc).limit(ANSWERED_LIMIT).to_a
      @answerable_ids = TransactionQuestion.annotatable_by(Current.user).pluck(:id).to_set
    end

    def newest_first(scope)
      scope.to_a.sort_by { |reimbursement| [ reimbursement.entry.date, reimbursement.entry.created_at ] }.reverse
    end
end
