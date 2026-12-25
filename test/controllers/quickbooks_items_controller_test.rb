require "test_helper"

class QuickbooksItemsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper, QuickbooksTestHelper

  setup do
    sign_in @user = users(:family_admin)
    enable_preview(@user)
    @item = create_quickbooks_item
    create_settled_transaction(name: "Office chairs")
    @item.chart.prepare!
  end

  test "is for admins with preview features on" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    get quickbooks_items_url
    assert_redirected_to root_path

    sign_in member = users(:family_member)
    enable_preview(member)
    get quickbooks_items_url
    assert_redirected_to accounts_path
  end

  test "lists and shows a connection" do
    @item.log!("sync_failed", level: "error", message: "No answer")

    get quickbooks_items_url
    assert_response :success
    assert_select "a[href=?]", quickbooks_item_path(@item)

    get quickbooks_item_url(@item)
    assert_response :success
    assert_select "input[name=?][value=?]", "mappings[#{@item.mappings.find_by!(kind: "bank", enabled: true).id}]", "Checking Account"
    assert_match "No answer", response.body
  end

  test "another admin cannot open a connection that is not theirs" do
    other = users(:family_member)
    other.update!(role: "admin")
    enable_preview(other)
    sign_in other

    get quickbooks_item_url(@item)

    assert_response :not_found
  end

  test "saves settings and the accounts to send" do
    patch quickbooks_item_url(@item), params: { quickbooks_item: {
      start_date: "2026-01-01", send_uncategorized: "1", sending_enabled: "0", account_ids: [ "", accounts(:credit_card).id ]
    } }

    assert_redirected_to quickbooks_item_path(@item)
    @item.reload
    assert_equal [ Date.new(2026, 1, 1), true, false ], [ @item.start_date, @item.send_uncategorized, @item.sending_enabled ]
    assert_equal [ accounts(:credit_card).id ], @item.enabled_account_ids
  end

  test "cannot choose an account the member has no access to" do
    accounts(:depository).update!(owner: users(:family_member))

    patch quickbooks_item_url(@item), params: { quickbooks_item: { start_date: "2026-01-01", account_ids: [ accounts(:depository).id ] } }

    assert_empty @item.reload.enabled_account_ids
  end

  test "refuses settings without a start date" do
    patch quickbooks_item_url(@item), params: { quickbooks_item: { start_date: "" } }

    assert_response :unprocessable_entity
  end

  test "renames where things go, all or nothing" do
    bank, card = @item.mappings.accounts.enabled.ordered.to_a

    patch update_mappings_quickbooks_item_url(@item), params: { mappings: { bank.id => "Business Checking", card.id => "x" * 101 } }
    assert_response :unprocessable_entity
    assert_equal "Checking Account", bank.reload.remote_name

    patch update_mappings_quickbooks_item_url(@item), params: { mappings: { bank.id => "Business Checking" } }
    assert_redirected_to quickbooks_item_path(@item)
    assert_equal "Business Checking", bank.reload.remote_name
  end

  test "disconnecting keeps the connection's record" do
    @item.outbox.next_postings(limit: 1)
    Provider::QuickbooksOnline.any_instance.expects(:revoke)

    assert_no_difference -> { QuickbooksPosting.count } do
      delete quickbooks_item_url(@item)
    end

    assert_redirected_to quickbooks_items_path
    assert_not @item.reload.connected?
  end

  test "syncs on request" do
    assert_enqueued_with(job: SyncJob) { post sync_quickbooks_item_url(@item) }
    assert_redirected_to quickbooks_item_path(@item)
  end

  test "names what took over a sent transaction, so a wrong match shows" do
    entry = create_settled_transaction(amount: 77, name: "Lunch")
    @item.outbox.each_posting(limit: 10) { |posting| @item.outbox.confirm!(posting, remote_type: "Purchase", remote_id: "1") }
    entry.destroy!
    create_settled_transaction(amount: 77, name: "Taxi")
    @item.outbox.relink_returned_entries!

    get quickbooks_item_url(@item)
    assert_match "Lunch", response.body
    assert_match "Taxi", response.body
  end

  test "settles an unanswered posting the member found in QuickBooks" do
    posting = @item.outbox.next_postings(limit: 1).sole
    @item.outbox.attempt!(posting, "body")
    @item.outbox.may_repeat?(posting, alike: true)

    get quickbooks_item_url(@item)
    assert_select "form[action=?]", settle_quickbooks_item_posting_path(@item, posting)

    post settle_quickbooks_item_posting_url(@item, posting)
    assert_redirected_to quickbooks_item_path(@item)
    assert posting.reload.sent?
  end

  test "retries a refused posting" do
    posting = @item.outbox.next_postings(limit: 1).sole
    @item.outbox.reject!(posting, code: "6210", message: "The books are closed")

    get quickbooks_item_url(@item)
    assert_match "The books are closed", response.body

    post retry_quickbooks_item_posting_url(@item, posting)
    assert_redirected_to quickbooks_item_path(@item)
    assert_not QuickbooksPosting.exists?(posting.id)
  end

  private
    def enable_preview(user)
      user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    end
end
