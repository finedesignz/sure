class Transactions::ReimbursementsController < ApplicationController
  include TransactionFollowupLists

  before_action :require_preview_features!

  def index
    load_reimbursements_list

    respond_to do |format|
      format.html do
        @breadcrumbs = [
          [ t("breadcrumbs.home"), root_path ],
          [ t("breadcrumbs.transactions"), transactions_path ],
          [ t(".title"), nil ]
        ]
      end
      format.csv do
        send_data Transaction::ReimbursementCsv.new(@unpaid).generate,
                  filename: "reimbursements-#{Date.current.iso8601}.csv",
                  type: "text/csv"
      end
    end
  end

  # Marks the ticked transactions as paid back.
  def settle
    reimbursed_on = TransactionReimbursement.parse_date(params[:reimbursed_on])
    return redirect_to transactions_reimbursements_path, alert: t(".invalid_date") unless reimbursed_on

    settled = settle_selected(reimbursed_on)
    return redirect_to transactions_reimbursements_path, alert: t(".nothing_selected") if settled.zero?

    redirect_to transactions_reimbursements_path, notice: t(".settled", count: settled)
  end

  private
    # Returns how many were marked.
    def settle_selected(reimbursed_on)
      selected = TransactionReimbursement.annotatable_by(Current.user).owed.where(id: Array(params[:ids]))

      TransactionReimbursement.transaction do
        # A split edit locks its parts' transactions too, so a part can't be
        # marked paid while it is being removed. Read again once locked.
        Transaction.where(id: selected.pluck(:transaction_id)).order(:id).lock.load

        selected.with_entry.to_a.each do |reimbursement|
          reimbursement.update!(reimbursed_on: reimbursed_on)
          reimbursement.entry.mark_user_modified!
        end.size
      end
    end
end
