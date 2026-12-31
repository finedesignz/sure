# What the reimbursements and open questions pages show. Saves from the drawer
# load the same, to redraw the page it was opened from.
module TransactionFollowupLists
  extend ActiveSupport::Concern

  PAID_LIMIT = 50
  ANSWERED_LIMIT = 50

  private
    # Redraws the follow-up list under the drawer, when it was opened from one.
    def followup_list_stream
      return unless preview_features_enabled? && request.referer

      case URI.parse(request.referer).path
      when transactions_reimbursements_path
        load_reimbursements_list
        turbo_stream.replace("reimbursements_list", template: "transactions/reimbursements/index")
      when transactions_questions_path
        load_questions_list
        turbo_stream.replace("open_questions_list", template: "transactions/questions/index")
      end
    rescue URI::Error
      nil
    end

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
