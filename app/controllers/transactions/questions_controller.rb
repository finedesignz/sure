class Transactions::QuestionsController < ApplicationController
  ANSWERED_LIMIT = 50

  before_action :require_preview_features!

  def index
    scope = TransactionQuestion.visible_to(Current.user).with_entry
    @open = scope.open.order(:created_at, :id).to_a

    respond_to do |format|
      format.html do
        @answered = scope.answered.order(answered_at: :desc, id: :desc).limit(ANSWERED_LIMIT).to_a
        @answerable_ids = TransactionQuestion.annotatable_by(Current.user).pluck(:id).to_set
        @breadcrumbs = [
          [ t("breadcrumbs.home"), root_path ],
          [ t("breadcrumbs.transactions"), transactions_path ],
          [ t(".title"), nil ]
        ]
      end
      format.csv do
        send_data Transaction::QuestionCsv.new(@open).generate,
                  filename: "open-questions-#{Date.current.iso8601}.csv",
                  type: "text/csv"
      end
    end
  end
end
