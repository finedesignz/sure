require "test_helper"

class QuickbooksItem::ReturnedEntriesTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  setup { @item = create_quickbooks_item }

  test "a transaction that comes back under a new id counts as sent" do
    entry = create_settled_transaction(amount: 30)
    send_all
    entry.destroy!
    create_settled_transaction(amount: 30, name: "Under another name", category: nil)
    another = create_settled_transaction(amount: 30)

    assert_equal [ another.id ], send_all.flat_map { |posting| posting.posting_entries.pluck(:entry_id) }
    assert_empty send_all
    assert_empty @item.postings.changed_since_sent
  end

  test "so does one in an account that was added again" do
    connected = accounts(:connected)
    connected.update_columns(created_at: 1.year.ago)
    @item.chart.for_account(connected).update!(enabled: true)
    create_settled_transaction(account: connected, amount: 30)
    send_all
    Entry.where(account: connected).destroy_all
    connected.destroy!

    create_settled_transaction(amount: 30, name: "Unrelated, in an account that was there before")
    assert_equal [ "Unrelated, in an account that was there before" ], send_all.map(&:memo)

    again = Account.create!(family: @item.family, owner: @item.user, name: "Again", balance: 0, currency: "USD", accountable: Depository.new)
    again.update_columns(created_at: 1.minute.from_now)
    @item.chart.for_account(again).update!(enabled: true)
    create_settled_transaction(account: again, amount: 30)
    assert_empty send_all
  end

  test "holds back what another connection seems to have sent to the same company" do
    entry = create_settled_transaction(amount: 30)
    posting = @item.outbox.next_postings(limit: 1).sole
    @item.update!(family: Family.create!(name: "Moved", currency: "USD"))
    @item = create_quickbooks_item
    entry.reload.destroy!
    create_settled_transaction(amount: 30)
    assert_equal 1, @item.planner.ready_count, "the other connection never sent it"

    posting.update!(request_body: "body")
    assert_empty send_all
    assert_equal({ sent_elsewhere: 1 }, @item.planner.waiting)
    assert_empty @item.postings

    create_settled_transaction(amount: 30, name: "A second one")
    assert_equal 1, send_all.size
    assert_empty send_all
  end

  test "nor does a transfer carry along a leg sent elsewhere" do
    transfer = create_settled_transfer
    @item.mappings.find_by!(key: QuickbooksMapping.key_for(accounts(:depository))).update!(enabled: false)
    assert_equal 1, send_all.size
    @item.update!(family: Family.create!(name: "Moved", currency: "USD"))
    paid = transfer.outflow_transaction
    transfer.inflow_transaction.entry.destroy!
    @item = create_quickbooks_item
    received = create_settled_transaction(account: accounts(:credit_card), amount: -250, category: nil)
    paid.entry.reload.update!(date: 5.days.ago.to_date)
    Transfer.create!(outflow_transaction: Transaction.find(paid.id), inflow_transaction: received.entryable, status: "confirmed")

    assert_empty send_all
    assert_equal({ sent_elsewhere: 1, transfer_sent_elsewhere: 1 }, @item.planner.waiting)
  end

  test "a relink that fails halfway starts over" do
    entry = create_settled_transaction(amount: 30)
    send_all
    entry.destroy!
    create_settled_transaction(amount: 30)
    @item.stubs(:log!).raises(IOError)

    assert_raises(IOError) { @item.outbox.relink_returned_entries! }
    assert_empty @item.postings.relinked
    @item.unstub(:log!)
    @item.outbox.relink_returned_entries!
    assert_equal 1, @item.postings.relinked.count
  end

  test "a split said to be different still accounts for one transaction only" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)
    send_all
    entry.reload.destroy!
    create_settled_transaction(amount: 100)
    assert_empty send_all
    @item.outbox.unlink!(@item.postings.relinked.first)
    2.times { create_settled_transaction(amount: 100) }

    assert_equal 2, send_all.size
  end

  test "keeps the wording of a member who left to themselves" do
    entry = create_settled_transaction(amount: 30, name: "Private")
    send_all
    let_manage_quickbooks(users(:family_member))
    entry.destroy!
    create_settled_transaction(amount: 30)
    @item.adopt!(users(:family_member))
    @item.update_settings({ start_date: 30.days.ago.to_date, sending_enabled: true }, account_ids: [ accounts(:depository).id ])
    @item = QuickbooksItem.find(@item.id)

    assert_empty send_all
    assert_nil @item.postings.sole.memo
  end

  test "splits don't hide what was sent" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)
    send_all
    entry.reload.destroy!
    whole = create_settled_transaction(amount: 100)
    assert_empty send_all
    assert_equal({ split_changed: 1 }, @item.reload.planner.waiting)

    split_settled(whole, 70, 30)
    assert_empty send_all
  end

  test "splitting or editing a returned transaction does not release it" do
    entry = create_settled_transaction(amount: 100)
    send_all
    entry.destroy!
    copy = create_settled_transaction(amount: 100)
    assert_empty send_all

    copy.update!(amount: 90)
    assert_empty send_all
    copy.update!(amount: 100)
    split_settled(copy, 60, 40)
    assert_empty send_all
  end

  test "a split sent in part holds back the whole when it returns" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)
    @item.outbox.each_posting(limit: 1) { |posting| hand_over(posting) }
    entry.reload.destroy!
    create_settled_transaction(amount: 100)

    assert_empty send_all
  end

  test "the other leg of a returned transfer clears against what was sent" do
    transfer = create_settled_transfer(to: accounts(:connected))
    send_all
    transfer.outflow_transaction.entry.destroy!
    paid = create_settled_transaction(amount: 250, category: nil)
    Transfer.create!(outflow_transaction: paid.entryable, inflow_transaction: transfer.inflow_transaction.reload, status: "confirmed")
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)

    posting = send_all.sole

    assert_equal [ "deposit", QuickbooksMapping::TRANSFER_CLEARING ], [ posting.kind, posting.document["counter_key"] ]
  end

  test "the member can send one after all, for good" do
    entry = create_settled_transaction(amount: 30)
    sent = send_all.sole
    entry.destroy!
    create_settled_transaction(amount: 30)
    assert_empty send_all
    assert_equal [ sent ], @item.postings.relinked

    @item.outbox.unlink!(sent)

    assert_equal 1, send_all.size
    assert_empty @item.postings.relinked
    assert_empty send_all
  end

  test "one click is enough, whatever else looks alike" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)
    twin = create_settled_transaction(amount: 100)
    send_all
    entry.reload.destroy!
    twin.destroy!
    create_settled_transaction(amount: 100)
    assert_empty send_all

    @item.outbox.unlink!(@item.postings.relinked.first)

    assert_equal 1, send_all.size
    assert_empty @item.postings.relinked
  end

  test "an entry the member told apart does not hide the original when it returns" do
    first = create_settled_transaction(amount: 5)
    sent = send_all.sole
    first.destroy!
    second = create_settled_transaction(amount: 5)
    assert_empty send_all
    @item.outbox.unlink!(sent)
    assert_equal 1, send_all.size

    second.reload.destroy!
    2.times { create_settled_transaction(amount: 5) }

    assert_empty send_all
    assert_empty send_all
  end

  test "stays quick with thousands of returned transactions" do
    posting = @item.postings.create!(kind: "expense", date: Date.current, amount: 1, currency: "USD", request_id: "x", request_body: "x", status: "sent")
    rows = Array.new(3000) do |index|
      id = SecureRandom.uuid
      { quickbooks_item_id: @item.id, quickbooks_posting_id: posting.id, entry_id: id, root_entry_id: id, created_at: 1.day.ago,
        account_id: accounts(:depository).id, date: (3 + index % 25).days.ago.to_date, amount: 50_000 + index, root_amount: 50_000 + index }
    end
    QuickbooksPostingEntry.insert_all!(rows)
    entry = create_settled_transaction(amount: 1)

    queries = capture_sql_queries { assert_empty QuickbooksItem::ReturnedEntries.new(@item).matches }

    assert_operator queries.size, :<, 15
    assert_equal [ entry.id ], @item.planner(only: [ entry.id ]).ready_entry_ids
  end

  private
    def send_all
      @item.reload.outbox.each_posting(limit: 50).map { |posting| hand_over(posting) }
    end

    def hand_over(posting)
      @item.outbox.attempt!(posting, "body")
      @item.outbox.confirm!(posting, remote_type: "Purchase", remote_id: "1")
      posting
    end
end
