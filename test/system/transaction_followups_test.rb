require "application_system_test_case"

class TransactionFollowupsSystemTest < ApplicationSystemTestCase
  include EntriesTestHelper

  setup do
    enable_preview_features(users(:family_admin), users(:family_member), users(:empty))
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
    assert_text "Nothing is waiting to be paid back"

    visit transactions_questions_url
    fill_in "Answer", with: "Two clients"
    click_on "Save answer"
    assert_text "No open questions"
    assert_text "Two clients"
  end

  test "saving in a list drawer updates the list on a narrow screen" do
    original_size = page.current_window.size
    @entry.transaction.create_reimbursement!
    @entry.transaction.questions.create!(question: "Who attended?")
    page.current_window.resize_to(390, 844)

    visit transactions_reimbursements_url
    click_on "Client lunch"
    # Closing straight after typing must not lose the edit.
    within "##{dom_id(@entry, :reimbursement)}" do
      fill_in "Paid back by", with: "Acme"
    end
    find("dialog[open] button[title='Close']").click
    wait_until { @entry.transaction.reload.reimbursement.owed_by == "Acme" }
    assert_equal "Acme", @entry.transaction.reload.reimbursement.owed_by
    assert_text "Acme"

    click_on "Client lunch"
    within "##{dom_id(@entry, :reimbursement)}" do
      # A Date, not a string: typed text lands in the wrong parts of a date input.
      fill_in "Paid back on", with: Date.current
      find_field("Paid back on").send_keys(:tab)
    end
    wait_until { @entry.transaction.reload.reimbursement.paid? }
    assert @entry.transaction.reload.reimbursement.paid?
    find("dialog").send_keys(:escape)
    assert_text "Nothing is waiting to be paid back"

    visit transactions_questions_url
    click_on "Client lunch"
    within "##{dom_id(@entry, :questions)}" do
      fill_in "Answer", with: "Two clients"
      click_on "Save answer"
      assert_text "Answered"
    end
    find("dialog").send_keys(:escape)
    assert_text "No open questions"
  ensure
    page.current_window.resize_to(*original_size) if original_size
  end

  test "a drawer save redraws the list and keeps the rows ticked for settling" do
    @entry.transaction.create_reimbursement!
    taxi = create_transaction(amount: 20, name: "Taxi", account: accounts(:depository))
    taxi.transaction.create_reimbursement!

    visit transactions_reimbursements_url
    find("input[aria-label='Select Taxi']").click
    fill_in "Paid back on", with: Date.current - 14

    click_on "Client lunch"
    within "dialog[open]" do
      fill_in "Amount", with: "100"
      find_field("Amount").send_keys(:tab)
    end
    within "#reimbursements_list" do
      assert_text "$100.00"
    end
    find("dialog[open] button[title='Close']").click

    assert find("input[aria-label='Select Taxi']").checked?
    assert_equal (Date.current - 14).iso8601, find_field("Paid back on").value
  end

  private
    def enable_preview_features(*users)
      users.each { |user| user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true)) }
    end
end
