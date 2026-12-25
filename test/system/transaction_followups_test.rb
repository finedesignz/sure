require "application_system_test_case"

class TransactionFollowupsSystemTest < ApplicationSystemTestCase
  include EntriesTestHelper

  setup do
    sign_in users(:family_admin)
    Entry.delete_all
    @entry = create_transaction(amount: 84.2, name: "Client lunch", account: accounts(:depository))
  end

  test "flags a transaction, asks a question, then settles and answers them" do
    visit transaction_url(@entry)
    find("summary", text: /follow-ups/i).click

    within "##{dom_id(@entry, :reimbursement)}" do
      find("label[for='reimbursement_reimbursable']:not(.text-primary)").click
      fill_in "Paid back by", with: "Acme"
      find_field("Paid back by").send_keys(:tab)
    end

    within "##{dom_id(@entry, :questions)}" do
      fill_in "New question", with: "Who attended?"
      click_on "Add question"
      assert_text "Who attended?"
      fill_in "Answer", with: "Ask Sam"
      click_on "Save answer"
      assert_text "Answered"
      click_on "Reopen"
      assert_text "Open"
    end

    wait_until { @entry.transaction.reload.reimbursement&.owed_by == "Acme" }

    visit transactions_reimbursements_url
    assert_text "Client lunch"
    find("input[aria-label='Select Client lunch']").click
    click_on "Mark as reimbursed"
    assert_text "Marked 1 transaction as reimbursed"
    assert_text "Nothing is waiting to be paid back"

    visit transactions_questions_url
    fill_in "Answer", with: "Two clients"
    click_on "Save answer"
    assert_text "No open questions"
    assert_text "Two clients"
  end
end
