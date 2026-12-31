class TransactionQuestionsController < ApplicationController
  include TransactionFollowupDrawer

  before_action :set_question, only: %i[update destroy]

  def create
    question = nil

    # Locked so a merge can't remove the transaction while the question is added.
    @entry.transaction.with_lock do
      question = @entry.transaction.questions.create(question_params.slice(:question).merge(asked_by: Current.user))
      keep_from_sync! if question.persisted?
    end

    respond_with_section(:questions, alert: question.errors.full_messages.to_sentence.presence)
  end

  # From the drawer and from the open questions page: an answer closes the
  # question, `reopen` opens it again.
  def update
    saved = if params[:reopen].present?
      @question.reopen!
    else
      @question.record_answer(question_params[:answer])
    end

    alert = saved ? nil : @question.errors.full_messages.to_sentence
    keep_from_sync! if saved

    if params[:from_list].present?
      redirect_to transactions_questions_path, alert: alert, status: :see_other
    else
      respond_with_section(:questions, alert: alert)
    end
  end

  def destroy
    @question.destroy!
    respond_with_section(:questions)
  end

  private
    def set_question
      @question = @entry.transaction.questions.find(params[:id])
    end

    def question_params
      params.expect(transaction_question: [ :question, :answer ])
    end
end
