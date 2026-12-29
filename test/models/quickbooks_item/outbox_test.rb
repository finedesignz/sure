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

  test "a claim that never left Sure is planned afresh" do
    outbox.next_postings(limit: 5)

    @entry.update!(amount: 20)
    assert_equal [ 20 ], outbox.next_postings(limit: 5).map { |posting| posting.amount.to_i }

    @entry.update!(excluded: true)
    assert_empty outbox.next_postings(limit: 5)
    assert_empty @item.postings
  end

  test "a released claim cannot be sent" do
    posting = outbox.next_postings(limit: 5).sole
    outbox.release_unsent!

    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
  end

  test "each posting follows what the member changed while the run was going" do
    3.times { create_settled_transaction }

    offered = 0
    outbox.each_posting(limit: 10) do
      offered += 1
      QuickbooksItem.find(@item.id).update_settings({}, account_ids: []) if offered == 2
    end

    assert_equal 2, offered
  end

  test "a manual retry still knows QuickBooks may hold the posting" do
    posting = outbox.next_postings(limit: 1).sole
    outbox.attempt!(posting, "body")
    outbox.retry!(posting)

    assert_equal 0, posting.reload.attempts
    assert posting.handed_over?
    outbox.release_unsent!
    assert_equal [ posting ], outbox.next_postings(limit: 1)
  end

  test "an unusable account holds all of its transactions and rejects none" do
    create_settled_transaction
    posting = outbox.next_postings(limit: 1).sole
    outbox.hold!(posting, posting.counter_mapping, problem: "Inactive")

    assert_empty outbox.next_postings(limit: 5)
    assert_empty @item.postings
    assert_equal({ account_problem: 2 }, @item.reload.planner.waiting)

    @item.mappings.find_by!(problem: "Inactive").update!(remote_name: "Groceries")
    assert_equal 2, outbox.next_postings(limit: 5).size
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

  test "repeats on its own for a few days only, then asks the member" do
    posting = unanswered_posting
    assert outbox.may_repeat?(posting, alike: false)

    travel 4.days do
      assert_not outbox.may_repeat?(posting, alike: false)
      assert_equal [ posting ], @item.postings.needs_attention

      outbox.retry!(posting)
      assert_empty @item.postings.needs_attention
      assert outbox.may_repeat?(posting, alike: true)
      assert_not outbox.may_repeat?(posting, alike: true), "cleared for one sending only"
    end
  end

  test "asks the member when QuickBooks holds one just like it" do
    posting = unanswered_posting
    assert_not outbox.may_repeat?(posting, alike: true)

    outbox.settle!(posting)
    assert posting.reload.sent?
    assert_empty outbox.next_postings(limit: 5)
  end

  test "a run that is under way sends nothing the member settled meanwhile" do
    posting = unanswered_posting
    outbox.retry!(posting)
    outbox.settle!(QuickbooksPosting.find(posting.id))

    assert_not outbox.may_repeat?(posting, alike: false)
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
    outbox.reject!(posting, code: "1", message: "Refused")
    assert posting.reload.sent?
  end

  test "hands nothing over that the member stopped sending at the last moment" do
    posting = outbox.next_postings(limit: 1).sole
    QuickbooksItem.find(@item.id).update_settings({}, account_ids: [])
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }

    QuickbooksItem.find(@item.id).update_settings({ sending_enabled: false }, account_ids: [ accounts(:depository).id ])
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
    assert_not posting.reload.handed_over?
  end

  test "hands nothing over that the settings leave out since it was claimed" do
    posting = outbox.next_postings(limit: 1).sole
    QuickbooksItem.find(@item.id).update!(start_date: Date.tomorrow)
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }

    @entry.entryable.update!(category: nil)
    QuickbooksItem.find(@item.id).update!(start_date: 30.days.ago.to_date, send_uncategorized: true)
    posting = outbox.next_postings(limit: 1).sole
    QuickbooksItem.find(@item.id).update!(send_uncategorized: false)
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
  end

  test "a leg that follows an uncategorized one goes whatever the setting is now" do
    @item.update!(send_uncategorized: true)
    @entry.entryable.update!(category: nil)
    outbox.each_posting(limit: 5) { |posting| outbox.confirm!(posting, remote_type: "Purchase", remote_id: "1") }
    @item.update!(send_uncategorized: false)
    received = create_settled_transaction(account: accounts(:credit_card), amount: -12.34, category: nil)
    Transfer.create!(outflow_transaction: @entry.entryable, inflow_transaction: received.entryable, status: "confirmed")

    posting = outbox.next_postings(limit: 5).sole
    assert_equal QuickbooksMapping::UNCATEGORIZED_EXPENSE, posting.document["counter_key"]
    assert_equal "body", outbox.attempt!(posting, "body")
  end

  test "nor a transfer with a leg from before the start date" do
    transfer = create_settled_transfer
    transfer.inflow_transaction.entry.update!(date: 7.days.ago.to_date)
    posting = outbox.next_postings(limit: 5).find { |candidate| candidate.kind == "transfer" }
    QuickbooksItem.find(@item.id).update!(start_date: 6.days.ago.to_date)

    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
  end

  test "hands nothing over that was edited since it was claimed" do
    posting = outbox.next_postings(limit: 1).sole
    @entry.update!(amount: 20)

    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
    assert_equal 20, outbox.next_postings(limit: 1).sole.amount
  end

  test "hands nothing over that was matched as a transfer since it was claimed" do
    posting = outbox.next_postings(limit: 1).sole
    received = create_settled_transaction(account: accounts(:credit_card), amount: -12.34, category: nil)
    transfer = Transfer.create!(outflow_transaction: @entry.entryable, inflow_transaction: received.entryable, status: "pending")
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }

    transfer.confirm!
    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
    assert_not posting.reload.handed_over?
  end

  test "hands nothing over that was given another currency since it was claimed" do
    posting = outbox.next_postings(limit: 1).sole
    @entry.update!(currency: "EUR")

    assert_raises(ActiveRecord::RecordNotFound) { outbox.attempt!(posting, "body") }
  end

  test "keeps a posting whose repeat was refused, and repeats it only when asked" do
    posting = unanswered_posting
    outbox.refused_repeat!(posting, code: "6000", message: "Account deleted")

    assert posting.reload.sending?
    assert_includes @item.postings.needs_attention, posting
    assert_match "Account deleted", posting.error_message
    travel 1.day + 1.minute do
      assert_not outbox.may_repeat?(posting, alike: false)
    end

    outbox.retry!(posting)
    assert outbox.may_repeat?(posting, alike: false)
  end

  test "a failed lookup keeps the word that a repeat was refused" do
    posting = unanswered_posting
    outbox.refused_repeat!(posting, code: "6000", message: "Account deleted")
    outbox.postpone!(posting.reload, code: "no_answer", message: "No answer")

    assert_equal QuickbooksItem::Outbox::REPEAT_REFUSED, posting.reload.error_code
    assert_match "Account deleted", posting.error_message
    assert_includes @item.postings.needs_attention, posting
  end

  test "asks the member before repeating a transaction changed since it was sent" do
    posting = unanswered_posting
    @entry.destroy!

    assert_not outbox.may_repeat?(posting.reload, alike: false)
    assert_equal QuickbooksItem::Outbox::PARKED, posting.reload.error_code

    outbox.retry!(posting)
    assert outbox.may_repeat?(posting, alike: false)
  end

  test "repeats a split part that came back under a new id" do
    posting = unanswered_posting
    posting.posting_entries.sole.update!(entry_id: SecureRandom.uuid, relinked_at: Time.current)

    assert outbox.may_repeat?(posting.reload, alike: false)
  end

  test "discards a refused posting, but never one the member settled" do
    posting = unanswered_posting
    outbox.settle!(QuickbooksPosting.find(posting.id))
    outbox.discard!(posting)
    assert posting.reload.sent?

    posting.update!(status: :sending)
    outbox.discard!(posting)
    outbox.discard!(posting)
    assert_empty @item.postings
  end

  test "claims nothing more once sending is switched off" do
    3.times { create_settled_transaction }

    offered = 0
    outbox.each_posting(limit: 10) do
      offered += 1
      QuickbooksItem.find(@item.id).update!(sending_enabled: false) if offered == 2
    end
    assert_equal 2, offered
  end

  test "only an unanswered posting can be settled by hand" do
    posting = outbox.next_postings(limit: 1).sole
    outbox.settle!(posting)
    assert posting.reload.sending?
  end

  test "repeats nothing the member no longer sends" do
    posting = unanswered_posting
    QuickbooksItem.find(@item.id).update!(sending_enabled: false)
    assert_not outbox.may_repeat?(posting, alike: false)
    assert_empty @item.postings.needs_attention

    QuickbooksItem.find(@item.id).update_settings({ sending_enabled: true }, account_ids: [])
    assert_not outbox.may_repeat?(posting, alike: false)
    assert_equal [ posting ], @item.postings.needs_attention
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

  test "a posting QuickBooks could not store for now waits, then starts afresh" do
    posting = outbox.next_postings(limit: 5).sole
    outbox.attempt!(posting, "body")
    outbox.release!(posting, posting.counter_mapping, problem: "In use", recheck_at: 1.hour.from_now)

    assert_empty outbox.next_postings(limit: 5)

    travel 2.hours
    fresh = outbox.next_postings(limit: 5).sole
    assert_not_equal posting.request_id, fresh.request_id
    assert_not fresh.handed_over?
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

  test "flags a sent transfer that was undone since" do
    transfer = create_settled_transfer
    outbox.next_postings(limit: 5).each do |posting|
      outbox.attempt!(posting, "body")
      outbox.confirm!(posting, remote_type: "Transfer", remote_id: "1")
    end
    transfer.outflow_transaction.update!(kind: "cc_payment")
    transfer.inflow_transaction.update!(kind: "funds_movement")
    assert_empty @item.postings.changed_since_sent

    transfer.reload.destroy!

    assert_equal [ "transfer" ], @item.postings.changed_since_sent.map(&:kind)
  end

  private
    def unanswered_posting
      outbox.next_postings(limit: 1).sole.tap { |posting| outbox.attempt!(posting, "body") }
    end

    # A fresh outbox each time, as every sync gets.
    def outbox
      @item.reload.outbox
    end
end
