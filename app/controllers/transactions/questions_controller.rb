class Transactions::QuestionsController < ApplicationController
  include TransactionFollowupLists

  before_action :require_preview_features!

  def index
    load_questions_list

    respond_to do |format|
      format.html do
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
