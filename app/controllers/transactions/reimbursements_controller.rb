class Transactions::ReimbursementsController < ApplicationController
  PAID_LIMIT = 50

  def index
    scope = TransactionReimbursement.visible_to(Current.user).counted.with_entry
    @unpaid = newest_first(scope.unpaid)

    respond_to do |format|
      format.html do
        @totals = TransactionReimbursement.totals(@unpaid)
        @paid = scope.paid.order(reimbursed_on: :desc, id: :desc).limit(PAID_LIMIT).to_a
        @settleable_ids = TransactionReimbursement.annotatable_by(Current.user).unpaid.pluck(:id).to_set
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
    reimbursed_on = parse_date(params[:reimbursed_on])
    return redirect_to transactions_reimbursements_path, alert: t(".invalid_date") unless reimbursed_on

    reimbursements = TransactionReimbursement.annotatable_by(Current.user)
                                             .unpaid
                                             .where(id: Array(params[:ids]))
                                             .with_entry
                                             .to_a
    return redirect_to transactions_reimbursements_path, alert: t(".nothing_selected") if reimbursements.empty?

    TransactionReimbursement.transaction do
      reimbursements.each do |reimbursement|
        reimbursement.update!(reimbursed_on: reimbursed_on)
        reimbursement.entry.mark_user_modified!
      end
    end

    redirect_to transactions_reimbursements_path, notice: t(".settled", count: reimbursements.size)
  end

  private
    def newest_first(scope)
      scope.to_a.sort_by { |reimbursement| [ reimbursement.entry.date, reimbursement.entry.created_at ] }.reverse
    end

    def parse_date(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      nil
    end
end
