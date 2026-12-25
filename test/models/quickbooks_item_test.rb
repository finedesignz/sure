require "test_helper"

class QuickbooksItemTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper, QuickbooksTestHelper

  setup do
    @item = create_quickbooks_item
    create_settled_transaction
  end

  test "disconnecting keeps the record of what was sent" do
    @item.outbox.next_postings(limit: 1)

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

  test "resetting a family's financial data removes the connection and its record" do
    @item.outbox.next_postings(limit: 1)
    Provider::Registry.stubs(:plaid_provider_for_region).returns(nil)

    Family::FinancialDataReset.new(user: users(:family_admin), dry_run: false, confirmed: true).call

    assert_equal [ 0, 0, 0 ], [ QuickbooksItem.count, QuickbooksPosting.count, QuickbooksPostingEntry.count ]
  end
end
