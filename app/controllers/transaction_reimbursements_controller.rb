class TransactionReimbursementsController < ApplicationController
  include TransactionFollowupDrawer

  def update
    alert = nil
    toggled = false

    # Locked so two quick saves can't both insert the row.
    @entry.transaction.with_lock do
      flagged = @entry.transaction.reimbursement.present?

      if flag_param == "0"
        @entry.transaction.reimbursement&.destroy!
        toggled = flagged
      else
        alert = save_reimbursement
        toggled = !flagged
      end
    end

    # The fields appear and disappear with the switch. Saving one of them leaves
    # the section alone, so the user keeps their place in the next one.
    respond_with_section(:reimbursement, alert: alert, replace: toggled || alert.present?)
  end

  private
    def flag_param
      params.dig(:reimbursement, :reimbursable)
    end

    def reimbursement_params
      params.require(:reimbursement).permit(:owed_by, :reimbursed_on)
    end

    # Returns why nothing was saved, or nil.
    def save_reimbursement
      reimbursement = @entry.transaction.reimbursement

      if reimbursement.nil?
        return t("transaction_reimbursements.update.not_an_expense") unless @entry.transaction.reimbursable_expense?

        reimbursement = @entry.transaction.build_reimbursement
      end

      if reimbursement.update(reimbursement_params)
        keep_from_sync!
        nil
      else
        reimbursement.errors.full_messages.to_sentence
      end
    end
end
