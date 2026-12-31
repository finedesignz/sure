require "test_helper"

class Transactions::QuestionsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    enable_preview_features(users(:family_admin), users(:family_member), users(:empty))
    sign_in users(:family_admin)
    @entry = create_transaction(amount: 100, name: "Unknown charge")
    @open = @entry.transaction.questions.create!(question: "What is this?")
    @entry.transaction.questions.create!(question: "Which card?", answer: "The blue one")
  end

  test "lists open and answered questions" do
    get transactions_questions_url

    assert_response :success
    assert_select "##{dom_id(@open)} textarea[name='transaction_question[answer]']"
    assert_select "p", text: "The blue one"
    assert_select "a[href=?][data-turbo-frame='drawer']", transaction_path(@entry, reload_on_close: true)
  end

  test "another family's questions are absent from the page and CSV" do
    sign_in users(:empty)

    get transactions_questions_url
    assert_response :success
    assert_select "##{dom_id(@open)}", count: 0
    assert_select "p", text: "The blue one", count: 0

    get transactions_questions_url(format: :csv)
    assert_response :success
    assert_empty CSV.parse(response.body, headers: true)
  end

  test "exports only the unanswered ones, each row self-contained" do
    get transactions_questions_url(format: :csv)

    assert_response :success
    rows = CSV.parse(response.body, headers: true)
    assert_equal [ "What is this?" ], rows.map { |row| row["question"] }
    assert_equal [ "1", "Unknown charge", "-100.0", "USD" ], rows.first.values_at("number", "name", "amount", "currency")
  end

  test "shows an empty state when nothing is open" do
    TransactionQuestion.delete_all

    get transactions_questions_url

    assert_response :success
    assert_select "p", text: I18n.t("transactions.questions.index.empty_title")
  end

  private
    def enable_preview_features(*users)
      users.each { |user| user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true)) }
    end
end
