class Transactions::ReimbursementsController < ApplicationController
  PAID_LIMIT = 50

  before_action :require_preview_features!

  def index
    scope = TransactionReimbursement.visible_to(Current.user).with_entry
    @unpaid = newest_first(scope.owed)

    respond_to do |format|
      format.html do
        @totals = TransactionReimbursement.totals(@unpaid)
        @paid = scope.paid.order(reimbursed_on: :desc, id: :desc).limit(PAID_LIMIT).to_a
        @settleable_ids = TransactionReimbursement.annotatable_by(Current.user).owed.pluck(:id).to_set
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

    def newest_first(scope)
      scope.to_a.sort_by { |reimbursement| [ reimbursement.entry.date, reimbursement.entry.created_at ] }.reverse
    end
end
