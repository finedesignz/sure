require "test_helper"

class QuickbooksItemTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper, QuickbooksTestHelper

  setup do
    @item = create_quickbooks_item
    create_settled_transaction
  end

  test "disconnecting keeps the record of what was sent" do
    @item.outbox.next_postings(limit: 1)
    Provider::QuickbooksOnline.any_instance.stubs(:revoke)

    assert_no_difference -> { QuickbooksPosting.count } do
      @item.disconnect!
    end

    assert_not @item.sending?
    assert_not_includes QuickbooksItem.syncable, @item
  end

  test "stops when its sender leaves the family or is deactivated" do
    users(:family_admin).update_columns(active: false)

    assert_not @item.reload.sending?
    assert_empty @item.enabled_account_ids
    assert_not_includes QuickbooksItem.syncable, @item
  end

  test "stops when its sender may no longer manage it" do
    users(:family_admin).update_columns(role: "member")

    assert_not QuickbooksItem.find(@item.id).sending?
    assert_not_includes QuickbooksItem.syncable, @item

    users(:family_admin).update_columns(role: "admin", preferences: { "preview_features_enabled" => false })
    assert_not QuickbooksItem.find(@item.id).sending?
  end

  test "a sync delivers through the edition's courier and comes back for the rest" do
    courier = mock
    courier.expects(:deliver).once
    @item.stubs(:courier).returns(courier)

    assert_enqueued_jobs(1, only: QuickbooksFollowUpSyncJob) do
      QuickbooksItem::Syncer.new(@item).perform_sync(nil)
    end
  end

  test "a sync sends nothing until sending is switched on" do
    @item.update!(sending_enabled: false)
    @item.stubs(:courier).returns(mock)

    QuickbooksItem::Syncer.new(@item).perform_sync(nil)

    assert_empty @item.postings
    assert @item.mappings.exists?(key: QuickbooksMapping.key_for(categories(:food_and_drink)))
  end

  test "only the latest follow-up syncs" do
    freeze_time
    QuickbooksFollowUpSyncJob.schedule(@item, at: 5.minutes.from_now)
    QuickbooksFollowUpSyncJob.schedule(@item, at: 10.minutes.from_now)

    @item.expects(:sync_later).once
    QuickbooksFollowUpSyncJob.new.perform(@item, 5.minutes.from_now.to_i)
    QuickbooksFollowUpSyncJob.new.perform(@item, 10.minutes.from_now.to_i)
  end

  test "a failed sync is logged, tried again later and still fails" do
    courier = mock
    courier.expects(:deliver).raises(IOError, "unreachable")
    @item.stubs(:courier).returns(courier)

    assert_enqueued_jobs(1, only: QuickbooksFollowUpSyncJob) do
      assert_raises(IOError) { QuickbooksItem::Syncer.new(@item).perform_sync(nil) }
    end

    assert_equal [ "sync_failed", "unreachable" ], @item.logs.recent.first.then { |log| [ log.event, log.message ] }
  end

  test "a new member starts paused and sees nothing of the last one's accounts" do
    @item.outbox.next_postings(limit: 1)
    @item.log!("rejected", posting: @item.postings.sole)
    heir = users(:family_member)
    let_manage_quickbooks(heir)
    heir.account_shares.delete_all

    @item.adopt!(heir)
    @item = QuickbooksItem.find(@item.id)

    assert_equal [ heir, false, Date.current ], [ @item.user, @item.sending_enabled, @item.start_date ]
    assert_empty @item.mappings.accounts.enabled
    assert_not_includes @item.visible_mappings.pluck(:remote_name), "Checking Account"
    assert_empty @item.visible_postings
    assert_empty @item.visible_logs
    assert_equal 1, @item.postings.count
  end

  test "still shows what it sent for its member once the account is gone" do
    posting = @item.outbox.next_postings(limit: 1).sole
    posting.posting_entries.sole.update!(account_id: SecureRandom.uuid)

    assert_equal [ posting ], @item.visible_postings

    let_manage_quickbooks(users(:family_member))
    @item.adopt!(users(:family_member))
    assert_empty QuickbooksItem.find(@item.id).visible_postings
  end

  test "what another connection was refused can still be sent" do
    posting = @item.outbox.next_postings(limit: 1).sole
    other = create_quickbooks_item(company_key: "elsewhere", accounts: [ accounts(:depository) ], start_date: 1.month.ago.to_date)
    posting.posting_entries.each { |claim| Entry.find(claim.entry_id).update!(date: 5.days.ago.to_date) }
    other.update_columns(family_id: families(:empty).id, company_key: @item.company_key)
    @item.update_columns(family_id: families(:empty).id, company_key: "gone")
    other.update_columns(family_id: families(:dylan_family).id)
    @item.update_columns(company_key: other.company_key)

    assert_equal 0, other.reload.planner.ready_count
    @item.outbox.reject!(posting, code: "6210", message: "Closed")
    assert_equal 1, other.reload.planner.ready_count
  end

  test "a claim another connection abandoned unsent can still be sent" do
    entry = create_settled_transaction
    @item.outbox.next_postings(limit: 5)
    @item.update!(family: Family.create!(name: "Moved", currency: "USD"))
    other = create_quickbooks_item
    entry.reload.update!(date: 5.days.ago.to_date)

    assert_equal 0, other.planner.ready_count
    travel(2.days) { assert_equal 1, other.planner.ready_count }
  end

  test "a sync that keeps failing waits for the nightly one" do
    @item.stubs(:courier).returns(stub.tap { |courier| courier.stubs(:deliver).raises(IOError) })
    syncer = QuickbooksItem::Syncer.new(@item)

    assert_enqueued_jobs QuickbooksItem::Syncer::MAX_FAILED_SYNCS - 1, only: QuickbooksFollowUpSyncJob do
      8.times { assert_raises(IOError) { syncer.perform_sync(nil) } }
    end
  end

  test "hides an account's problem from a member who can't open the account" do
    posting = @item.outbox.next_postings(limit: 1).sole
    @item.outbox.hold!(posting, posting.account_mapping, problem: "Checking is inactive")
    assert_equal [ "Checking is inactive" ], @item.visible_logs.pluck(:message)

    @item.mappings.accounts.each { |mapping| Account.find(mapping.record_id).update!(exclude_from_reports: true) }
    assert_empty QuickbooksItem.find(@item.id).visible_logs
  end

  test "follows its member to another family with its record" do
    member = users(:family_member)
    let_manage_quickbooks(member)
    accounts(:depository).update!(owner: member)
    @item.update!(user: member)
    @item.outbox.next_postings(limit: 1)
    family = Family.create!(name: "New", currency: "USD")

    member.transfer_to_family!(family)

    assert_equal family, @item.reload.family
    assert_equal 1, @item.postings.count
    assert_equal [ accounts(:depository).id ], @item.enabled_account_ids
  end

  test "resetting a family's financial data removes the connection and its record" do
    @item.outbox.next_postings(limit: 1)
    Provider::Registry.stubs(:plaid_provider_for_region).returns(nil)

    Family::FinancialDataReset.new(user: users(:family_admin), dry_run: false, confirmed: true).call

    assert_equal [ 0, 0, 0 ], [ QuickbooksItem.count, QuickbooksPosting.count, QuickbooksPostingEntry.count ]
  end

  test "renaming a mapping drops an account id written since it was read" do
    item = create_quickbooks_item(company_key: "rename-race")
    mapping = item.chart.for_account(accounts(:depository))
    item.mappings.load.each(&:reload)
    loaded = item.mappings.method(:find)
    item.mappings.define_singleton_method(:find) do |*ids|
      loaded.call(*ids).tap { QuickbooksMapping.where(id: mapping.id).update_all(remote_id: "OLD") }
    end

    assert item.rename_mappings(mapping.id => "Operating")

    assert_nil mapping.reload.remote_id
  end
end
