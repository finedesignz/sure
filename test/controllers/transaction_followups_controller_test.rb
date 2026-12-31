require "test_helper"

class TransactionFollowupsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    enable_preview_features(users(:family_admin), users(:family_member), users(:empty))
    sign_in @user = users(:family_admin)
    @entry = create_transaction(amount: 100, name: "Client lunch", account: accounts(:depository))
  end

  test "without preview features the pages redirect, writes are refused and entry points are hidden" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))

    [ transactions_reimbursements_url, transactions_questions_url ].each do |url|
      get url
      assert_redirected_to root_url
    end

    assert_no_difference [ "TransactionReimbursement.count", "TransactionQuestion.count" ] do
      patch transaction_reimbursement_url(@entry), params: { reimbursement: { reimbursable: "1" } }
      post transaction_questions_url(@entry), params: { transaction_question: { question: "Why?" } }
    end

    get transaction_url(@entry)
    assert_select "##{dom_id(@entry, :reimbursement)}", count: 0
    assert_select "##{dom_id(@entry, :questions)}", count: 0

    get transactions_url
    assert_select "a[href=?]", transactions_reimbursements_path, count: 0
  end

  test "the drawer offers follow-ups" do
    get transaction_url(@entry)

    assert_response :success
    assert_select "turbo-frame##{dom_id(@entry, :reimbursement)} input[type=checkbox][name='reimbursement[reimbursable]']"
    assert_select "turbo-frame##{dom_id(@entry, :questions)} textarea[name='transaction_question[question]']"
  end

  test "marks a transaction reimbursable, records who pays and when, then unmarks it" do
    patch transaction_reimbursement_url(@entry), params: { reimbursement: { reimbursable: "1" } }
    assert_redirected_to transaction_url(@entry)
    assert @entry.transaction.reload.reimbursement
    assert @entry.reload.user_modified?

    patch transaction_reimbursement_url(@entry),
      params: { reimbursement: { reimbursable: "1", owed_by: " Acme ", reimbursed_on: "2026-05-02" } }
    reimbursement = @entry.transaction.reload.reimbursement
    assert_equal "Acme", reimbursement.owed_by
    assert_equal Date.new(2026, 5, 2), reimbursement.reimbursed_on

    patch transaction_reimbursement_url(@entry), params: { reimbursement: { reimbursable: "0" } }, as: :turbo_stream
    assert_response :success
    assert_nil @entry.transaction.reload.reimbursement
  end

  test "a save from a follow-up list redraws that list, and only that one" do
    patch transaction_reimbursement_url(@entry), params: { reimbursement: { reimbursable: "1" } },
      headers: { "Referer" => transactions_reimbursements_url }, as: :turbo_stream
    assert_select "turbo-stream[action=replace][target=reimbursements_list]"

    post transaction_questions_url(@entry), params: { transaction_question: { question: "Why?" } },
      headers: { "Referer" => transactions_questions_url }, as: :turbo_stream
    assert_select "turbo-stream[action=replace][target=open_questions_list]"

    patch transaction_reimbursement_url(@entry), params: { reimbursement: { owed_by: "Acme" } },
      headers: { "Referer" => transactions_url }, as: :turbo_stream
    assert_select "turbo-stream[target=reimbursements_list]", count: 0

    patch transaction_url(@entry), params: { entry: { amount: "100", nature: "outflow" } },
      headers: { "Referer" => transactions_reimbursements_url }, as: :turbo_stream
    assert_select "turbo-stream[action=replace][target=reimbursements_list]"

    patch transaction_reimbursement_url(@entry), params: { reimbursement: { owed_by: "Sam" } },
      headers: { "Referer" => "mailto:x" }, as: :turbo_stream
    assert_response :success
  end

  test "reimbursement fields submit independently and preserve a later settlement" do
    reimbursement = @entry.transaction.create_reimbursement!
    get transaction_url(@entry)

    assert_select "turbo-frame##{dom_id(@entry, :reimbursement)} form", count: 3
    assert_select "form:has(input[name='reimbursement[owed_by]'])" do
      assert_select "input[name='reimbursement[reimbursed_on]']", count: 0
      assert_select "input[name='reimbursement[reimbursable]']", count: 0
    end
    assert_select "form:has(input[name='reimbursement[reimbursed_on]'])" do
      assert_select "input[name='reimbursement[owed_by]']", count: 0
    end

    post settle_transactions_reimbursements_url, params: { ids: [ reimbursement.id ], reimbursed_on: "2026-05-02" }
    patch transaction_reimbursement_url(@entry), params: { reimbursement: { owed_by: "Acme" } }, as: :turbo_stream

    assert_equal "Acme", reimbursement.reload.owed_by
    assert_equal Date.new(2026, 5, 2), reimbursement.reimbursed_on
  end

  test "a question cannot be updated under a different transaction" do
    other = create_transaction(account: accounts(:depository))
    question = other.transaction.questions.create!(question: "Which transaction?")

    patch transaction_question_url(@entry, question), params: { transaction_question: { answer: "Wrong one" } }

    assert_response :not_found
    assert question.reload.open?
    assert_nil question.answer
  end

  test "refuses to flag money coming in" do
    income = create_transaction(amount: -100, account: accounts(:depository))

    assert_no_difference "TransactionReimbursement.count" do
      patch transaction_reimbursement_url(income), params: { reimbursement: { reimbursable: "1" } }
    end
    assert_equal I18n.t("transaction_reimbursements.update.not_an_expense"), flash[:alert]
  end

  test "keeps the paid date when it is sent something that isn't one" do
    @entry.transaction.create_reimbursement!(reimbursed_on: Date.new(2026, 5, 2))

    [ "31/02/2026", "+999999999-01-01", "2026-01-01#{"0" * 200}" ].each do |junk|
      patch transaction_reimbursement_url(@entry), params: { reimbursement: { reimbursable: "1", reimbursed_on: junk } }
      assert_equal I18n.t("transactions.reimbursements.settle.invalid_date"), flash[:alert]
    end

    assert_equal Date.new(2026, 5, 2), @entry.transaction.reload.reimbursement.reimbursed_on
  end

  test "rejects params of the wrong shape" do
    patch transaction_reimbursement_url(@entry), params: { reimbursement: "x" }
    assert_response :bad_request

    post transaction_questions_url(@entry), params: { transaction_question: "x" }
    assert_response :bad_request
  end

  test "asks, answers, reopens and deletes a question" do
    assert_difference "TransactionQuestion.count", 1 do
      post transaction_questions_url(@entry), params: { transaction_question: { question: "Who attended?" } }, as: :turbo_stream
    end
    assert_response :success
    question = @entry.transaction.questions.sole
    assert_equal @user, question.asked_by

    patch transaction_question_url(@entry, question),
      params: { transaction_question: { answer: "Two clients" }, from_list: "true" }
    assert_redirected_to transactions_questions_url
    assert_not question.reload.open?

    patch transaction_question_url(@entry, question, reopen: true), as: :turbo_stream
    assert question.reload.open?

    patch transaction_question_url(@entry, question), params: { transaction_question: { answer: "Two clients" } }, as: :turbo_stream
    assert_not question.reload.open?

    assert_difference "TransactionQuestion.count", -1 do
      delete transaction_question_url(@entry, question), as: :turbo_stream
    end
  end

  test "does not save a blank question" do
    assert_no_difference "TransactionQuestion.count" do
      post transaction_questions_url(@entry), params: { transaction_question: { question: "  " } }
    end
    assert flash[:alert].present?
  end

  test "a read-only share can see follow-ups but not change them" do
    entry = create_transaction(amount: 30, account: accounts(:credit_card))
    question = entry.transaction.questions.create!(question: "Visible?")
    reimbursement = entry.transaction.create_reimbursement!
    sign_in users(:family_member)

    get transaction_url(entry)
    assert_response :success
    assert_select "textarea[name='transaction_question[question]']", count: 0

    patch transaction_reimbursement_url(entry), params: { reimbursement: { reimbursable: "0" } }
    post transaction_questions_url(entry), params: { transaction_question: { question: "No" } }
    patch transaction_question_url(entry, question), params: { transaction_question: { answer: "No" } }
    delete transaction_question_url(entry, question)
    post settle_transactions_reimbursements_url, params: { ids: [ reimbursement.id ], reimbursed_on: "2026-05-02" }

    assert_equal [ "Visible?" ], entry.transaction.questions.reload.map(&:question)
    assert question.reload.open?
    assert_nil reimbursement.reload.reimbursed_on
  end

  test "an account the user can't see is not found" do
    entry = create_transaction(amount: 30, account: accounts(:investment))
    sign_in users(:family_member)

    patch transaction_reimbursement_url(entry), params: { reimbursement: { reimbursable: "1" } }
    assert_response :not_found

    post transaction_questions_url(entry), params: { transaction_question: { question: "No" } }
    assert_response :not_found
  end

  private
    def enable_preview_features(*users)
      users.each { |user| user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true)) }
    end
end
