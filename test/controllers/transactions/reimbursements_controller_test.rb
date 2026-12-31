require "test_helper"

class Transactions::ReimbursementsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    enable_preview_features(users(:family_admin), users(:family_member), users(:empty))
    sign_in users(:family_admin)
    @lunch = create_transaction(amount: 100, name: "Client lunch")
    @reimbursement = @lunch.transaction.create_reimbursement!(owed_by: "Acme")
  end

  test "lists what is owed with its total" do
    create_transaction(amount: 25.5, name: "Taxi").transaction.create_reimbursement!

    get transactions_reimbursements_url

    assert_response :success
    assert_select "table", text: /Client lunch/
    assert_select "p", text: "$125.50"
    assert_select "input[type=checkbox][name='ids[]']", count: 2
    assert_select "a[href=?][data-turbo-frame='drawer']", transaction_path(@lunch)
  end

  test "shows an empty state when nothing is owed" do
    @reimbursement.destroy!

    get transactions_reimbursements_url

    assert_response :success
    assert_select "p", text: I18n.t("transactions.reimbursements.index.empty_title")
  end

  test "exports the unpaid list as CSV with formulas escaped" do
    @lunch.update!(name: "=SUM(A1)")
    create_transaction(amount: 7, name: "Paid already").transaction.create_reimbursement!(reimbursed_on: Date.current)

    get transactions_reimbursements_url(format: :csv)

    assert_response :success
    rows = CSV.parse(response.body, headers: true)
    assert_equal [ "'=SUM(A1)" ], rows.map { |row| row["name"] }
    assert_equal "100.0", rows.first["amount"]
    assert_equal "Acme", rows.first["owed_by"]
  end

  test "marks the ticked transactions as reimbursed" do
    post settle_transactions_reimbursements_url, params: { ids: [ @reimbursement.id ], reimbursed_on: "2026-05-02" }

    assert_redirected_to transactions_reimbursements_url
    assert_equal I18n.t("transactions.reimbursements.settle.settled", count: 1), flash[:notice]
    assert_equal Date.new(2026, 5, 2), @reimbursement.reload.reimbursed_on
    assert @lunch.reload.user_modified?
  end

  test "needs a date and a selection" do
    post settle_transactions_reimbursements_url, params: { ids: [ @reimbursement.id ], reimbursed_on: "soon" }
    assert_equal I18n.t("transactions.reimbursements.settle.invalid_date"), flash[:alert]

    post settle_transactions_reimbursements_url, params: { reimbursed_on: "2026-05-02" }
    assert_equal I18n.t("transactions.reimbursements.settle.nothing_selected"), flash[:alert]

    assert_nil @reimbursement.reload.reimbursed_on
  end

  test "another family's records stay out" do
    sign_in users(:empty)

    get transactions_reimbursements_url(format: :csv)
    assert_equal 1, CSV.parse(response.body).size

    post settle_transactions_reimbursements_url, params: { ids: [ @reimbursement.id ], reimbursed_on: "2026-05-02" }
    assert_nil @reimbursement.reload.reimbursed_on
  end

  private
    def enable_preview_features(*users)
      users.each { |user| user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true)) }
    end
end
