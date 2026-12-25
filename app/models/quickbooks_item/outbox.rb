# Hands an edition the next transactions to send and records what became of them.
# Everything that keeps a transaction from being posted twice lives here:
#
# 1. #claim writes the posting, and a unique row for each Sure entry it covers,
#    before QuickBooks hears of it.
# 2. #attempt! saves the exact request first. Until QuickBooks answers, only
#    that request is repeated, under the same request_id.
# 3. #reject! is only for an answer that says QuickBooks stored nothing. No
#    answer, or an unclear one, is #postpone!.
class QuickbooksItem::Outbox
  MAX_ATTEMPTS = 10
  # 20 characters: Desktop accepts at most 23.
  REQUEST_ID_BYTES = 10
  FIRST_RETRY_AFTER = 2.minutes
  LONGEST_RETRY_AFTER = 6.hours

  def initialize(item)
    @item = item
  end

  # Unanswered postings that may be repeated now, oldest first, then new ones.
  def next_postings(limit:)
    each_posting(limit: limit).to_a
  end

  # The same postings one at a time. Each new one is planned again and claimed
  # only when it is reached, so it follows what the member changed meanwhile.
  def each_posting(limit:)
    return enum_for(:each_posting, limit: limit) unless block_given?

    release_unsent!
    due = item.postings.due.where(attempts: ...MAX_ATTEMPTS).order(:created_at, :id).limit(limit).to_a
    due.each { |posting| yield posting }

    item.planner.ready_entry_ids(limit: limit - due.size).each do |entry_id|
      document = QuickbooksItem.find(item.id).planner(only: [ entry_id ]).documents.first
      posting = document && claim(document)
      yield posting if posting
    end
  end

  # Drops claims that never left Sure, so their entries are planned afresh.
  def release_unsent!
    item.postings.unsent.delete_all
  end

  # @return [QuickbooksPosting, nil] nil when another process holds an entry
  def claim(document)
    QuickbooksPosting.transaction(requires_new: true) do
      posting = item.postings.create!(
        kind: document.kind, date: document.date, amount: document.amount, currency: document.currency,
        document: document.to_h_for_posting, request_id: SecureRandom.hex(REQUEST_ID_BYTES)
      )
      document.entries.each { |entry| claim_entry(posting, entry) }
      posting
    end
  rescue ActiveRecord::RecordNotUnique
    nil
  end

  # Call right before sending. Returns the request to send: the one given the
  # first time, and that same one on every repeat. Raises RecordNotFound when the
  # claim was released meanwhile, in which case nothing may be sent.
  def attempt!(posting, request_body)
    posting.with_lock do
      attempts = posting.attempts + 1
      posting.update!(
        request_body: posting.request_body || request_body,
        attempts: attempts,
        last_attempt_at: Time.current,
        # Holds even if this process dies before it hears back.
        next_attempt_at: retry_delay(attempts).from_now
      )
    end
    posting.request_body
  end

  # `remote_id` may be nil: Desktop can confirm a repeated request without it.
  def confirm!(posting, remote_type:, remote_id:)
    posting.update!(status: :sent, remote_type: remote_type, remote_id: remote_id, sent_at: Time.current,
                    next_attempt_at: nil, error_code: nil, error_message: nil)
    item.log!("sent", posting: posting, details: { remote_type: remote_type, remote_id: remote_id })
  end

  def reject!(posting, code:, message:)
    posting.update!(status: :rejected, next_attempt_at: nil, error_code: code, error_message: message)
    item.log!("rejected", posting: posting, level: "error", code: code, message: message)
  end

  def postpone!(posting, code:, message:, retry_at: nil)
    posting.update!(error_code: code, error_message: message, next_attempt_at: retry_at || posting.next_attempt_at)

    if posting.attempts >= MAX_ATTEMPTS
      item.log!("needs_attention", posting: posting, level: "error", code: code, message: message)
      DebugLogEntry.capture(
        category: "provider_sync_error", level: "error", source: self.class.name, provider_key: "quickbooks",
        family: item.family, message: "QuickBooks never confirmed a posting",
        metadata: { quickbooks_item_id: item.id, quickbooks_posting_id: posting.id, code: code, attempts: posting.attempts }
      )
    else
      item.log!("retry_scheduled", posting: posting, level: "warn", code: code, message: message)
    end
  end

  # A member asked to try again. QuickBooks holds nothing of a rejected posting,
  # so its entries are released and planned afresh. An unanswered one may have
  # arrived, so it stays as it is and the same request is repeated.
  def retry!(posting)
    posting.with_lock do
      if posting.rejected?
        item.log!("retried", details: { kind: posting.kind, date: posting.date, amount: posting.amount.to_s })
        posting.destroy!
      elsif posting.sending?
        posting.update!(attempts: 0, next_attempt_at: nil)
        item.log!("retried", posting: posting)
      end
    end
  end

  # QuickBooks can't use the account behind `mapping`. That is one thing to fix,
  # not one per transaction, so everything that posts to it waits.
  def hold!(posting, mapping, problem:)
    mapping.update!(problem: problem)
    item.log!("account_problem", level: "error", message: problem)
    posting.delete unless posting.handed_over?
  end

  # When there is next something to send, or nil.
  def next_send_at
    return Time.current if item.planner.ready_count.positive?

    item.postings.unanswered.where(attempts: ...MAX_ATTEMPTS).minimum(Arel.sql("COALESCE(next_attempt_at, created_at)"))
  end

  private
    attr_reader :item

    def claim_entry(posting, entry)
      posting.posting_entries.create!(
        quickbooks_item: item, entry_id: entry.id, root_entry_id: entry.parent_entry_id || entry.id,
        account_id: entry.account_id, category_id: entry.entryable.category_id, date: entry.date, amount: entry.amount
      )
    end

    def retry_delay(attempts)
      [ FIRST_RETRY_AFTER * (2**(attempts - 1)), LONGEST_RETRY_AFTER ].min
    end
end
