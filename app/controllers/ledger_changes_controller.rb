class LedgerChangesController < ApplicationController
  before_action :require_admin!, only: :update

  def index
    @after_close_only = params[:filter] == "after_close"

    scope = LedgerChange.visible_to(Current.user)
    scope = scope.after_close if @after_close_only

    @pagy, @ledger_changes = pagy(
      scope.includes(:account, :user, :impersonator).order(created_at: :desc, id: :desc),
      limit: safe_per_page(30)
    )
    @books_closed_on = Current.family.books_closed_on
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.transactions"), transactions_path ],
      [ t("ledger_changes.index.title"), nil ]
    ]
  end

  def update
    # Only an empty field reopens the books. Anything else that casts to nil is
    # unreadable and would otherwise reopen them silently.
    submitted = params.expect(family: [ :books_closed_on ])[:books_closed_on]
    # A JSON body can send a boolean, which the date comparison cannot take.
    Current.family.books_closed_on = submitted if submitted.is_a?(String)

    if !submitted.is_a?(String) || (submitted != "" && Current.family.books_closed_on.nil?)
      redirect_to change_history_path, alert: t(".invalid_date")
    elsif Current.family.save
      redirect_to change_history_path, notice: t(".updated")
    else
      errors = Current.family.errors
      redirect_to change_history_path, alert: errors.include?(:books_closed_on) ? t(".invalid_date") : errors.full_messages.to_sentence
    end
  end
end
