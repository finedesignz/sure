require "test_helper"

class QuickbooksItem::OutboxTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  setup do
    @item = create_quickbooks_item
    @entry = create_settled_transaction(amount: 12.34)
  end

  test "claims an entry once, whoever asks" do
    document = @item.planner.documents.sole

    assert outbox.claim(document)
    assert_no_difference -> { QuickbooksPosting.count } do
      assert_nil outbox.claim(document)
    end
  end

  test "stopping early leaves the rest unclaimed" do
    create_settled_transaction(amount: 5)

    assert_difference -> { @item.postings.count }, 1 do
      outbox.each_posting(limit: 10) { break }
    end
  end

  test "a claimed transfer holds both of its legs" do
    transfer = create_settled_transfer

    posting = outbox.next_postings(limit: 10).find { |candidate| candidate.kind == "transfer" }

    assert_equal [ transfer.inflow_transaction.entry.id, transfer.outflow_transaction.entry.id ].sort,
                 posting.posting_entries.pluck(:entry_id).sort
  end

  test "repeats an unanswered posting with the same request, and only when due" do
    posting = outbox.next_postings(limit: 5).sole
    assert_equal "first", outbox.attempt!(posting, "first")
    outbox.postpone!(posting, code: "timeout", message: "No answer")

    assert_empty outbox.next_postings(limit: 5)

    travel 10.minutes do
      repeated = outbox.next_postings(limit: 5).sole
      assert_equal posting, repeated
      assert_equal posting.request_id, repeated.request_id
      assert_equal "first", outbox.attempt!(repeated, "second")
    end
  end

  test "a posting survives a crash between sending and the answer" do
    posting = outbox.next_postings(limit: 5).sole
    outbox.attempt!(posting, "body")

    travel(1.day) { assert_equal [ posting ], outbox.next_postings(limit: 5) }
  end

  test "stops repeating after the last attempt and reports it" do
    posting = outbox.next_postings(limit: 1).sole
    posting.update!(attempts: QuickbooksItem::Outbox::MAX_ATTEMPTS - 1)
    outbox.attempt!(posting, "body")

    assert_difference -> { DebugLogEntry.where(provider_key: "quickbooks").count } do
      outbox.postpone!(posting, code: "timeout", message: "No answer")
    end
    travel(1.week) { assert_empty outbox.next_postings(limit: 5) }

    request_id = posting.request_id
    outbox.retry!(posting)
    assert_equal [ request_id ], outbox.next_postings(limit: 5).map(&:request_id)
  end

  test "a sent posting is never offered again" do
    posting = outbox.next_postings(limit: 5).sole
    outbox.confirm!(posting, remote_type: "Purchase", remote_id: "145")

    travel(1.year) { assert_empty @item.postings.due }
    assert_empty outbox.next_postings(limit: 5)
    assert_no_difference(-> { QuickbooksPosting.count }) { outbox.retry!(posting) }
    assert_nil outbox.next_send_at
  end

  test "retrying a rejected posting plans the transaction afresh" do
    posting = outbox.next_postings(limit: 5).sole
    outbox.reject!(posting, code: "6000", message: "Refused")
    assert_empty outbox.next_postings(limit: 5)

    @entry.update!(amount: 20)
    outbox.retry!(posting)

    fresh = outbox.next_postings(limit: 5).sole
    assert_equal 20, fresh.amount
    assert_not_equal posting.request_id, fresh.request_id
  end

  test "flags sent postings whose transaction changed since" do
    posting = outbox.next_postings(limit: 5).sole
    outbox.confirm!(posting, remote_type: "Purchase", remote_id: "145")
    assert_empty @item.postings.changed_since_sent

    @entry.update!(amount: 99)
    assert_equal [ posting ], @item.postings.changed_since_sent

    @entry.destroy!
    assert_equal [ posting ], @item.postings.changed_since_sent
  end

  private
    # A fresh outbox each time, as every sync gets.
    def outbox
      @item.reload.outbox
    end
end
