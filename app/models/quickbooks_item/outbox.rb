# Hands an edition the next transactions to send and records what became of them.
# Everything that keeps a transaction from being posted twice lives here:
#
# 1. #claim writes the posting, and a unique row for each Sure entry it covers,
#    before QuickBooks hears of it.
# 2. #attempt! saves the exact request first. Until QuickBooks answers, only
#    that request is repeated, under the same request_id.
# 3. #reject! and #release! are only for an answer that says QuickBooks stored
#    nothing. No answer, or an unclear one, is #postpone!. A refusal of a repeat
#    says nothing about the first sending, so it is #refused_repeat!.
class QuickbooksItem::Outbox
  MAX_ATTEMPTS = 10
  # 20 characters: Desktop accepts at most 23.
  REQUEST_ID_BYTES = 10
  FIRST_RETRY_AFTER = 2.minutes
  LONGEST_RETRY_AFTER = 6.hours
  RECHECK_ACCOUNT_AFTER = 1.day
  PARKED = "parked".freeze
  REPEAT_REFUSED = "repeat_refused".freeze
  LONGEST_PARKING = 1.day
  REPEAT_FOR = 3.days

  def initialize(item)
    @item = item
  end

  # Unanswered postings to look for in QuickBooks now, oldest first, then new ones.
  # Whether one that isn't there is sent again, #may_repeat? decides.
  def next_postings(limit:)
    each_posting(limit: limit).to_a
  end

  # The same postings one at a time. Each new one is planned again and claimed
  # only when it is reached, so it follows what the member changed meanwhile.
  def each_posting(limit:)
    return enum_for(:each_posting, limit: limit) unless block_given?

    release_unsent!
    item.recheck_accounts!
    relink_returned_entries!
    due = item.postings.due.where(attempts: ...MAX_ATTEMPTS).order(:created_at, :id).limit(limit).to_a
    due.each { |posting| yield posting }

    room = limit - due.size
    item.planner.ready_entry_ids.each do |entry_id|
      break unless room.positive?

      current = QuickbooksItem.find(item.id)
      break unless current.sending?

      document = current.planner(only: [ entry_id ]).documents.first
      posting = document && claim(document) or next
      room -= 1
      yield posting
    end
  end

  # Drops claims that never left Sure, so their entries are planned afresh.
  def release_unsent!
    item.postings.unsent.delete_all
  end

  # An account that is deleted and imported again comes back with new entry ids.
  # Its transactions take over the claims of those they stand for, so they count
  # as sent, whatever happens to them next.
  def relink_returned_entries!
    QuickbooksItem::ReturnedEntries.new(item).matches.each do |claims, root|
      # In one piece: once a claim names its new entry, it isn't found again.
      QuickbooksPosting.transaction { relink!(claims, root) }
    end
  end

  # The member says a returned transaction is a different one after all. That
  # frees all of it, however many parts the sent one had.
  def unlink!(posting)
    roots = posting.posting_entries.where.not(relinked_at: nil).pluck(:root_entry_id)
    QuickbooksPosting.transaction do
      item.posting_entries.where(root_entry_id: roots).where.not(relinked_at: nil).group_by(&:root_entry_id).each do |root_id, claims|
        # Parts of one split stay together, so they still account for one transaction.
        gone_root_id = claims.first.relinked_from || claims.first.entry_id
        claims.each do |claim|
          claim.update!(entry_id: claim.relinked_from || claim.entry_id, root_entry_id: gone_root_id, refused_root_id: root_id,
                        relinked_from: nil, relinked_at: nil)
        end
      end
      item.log!("unlinked", posting: posting)
    end
  end

  # @return [QuickbooksPosting, nil] nil when another process holds an entry
  def claim(document)
    QuickbooksPosting.transaction(requires_new: true) do
      posting = item.postings.create!(
        user_id: item.user_id, kind: document.kind, date: document.date, amount: document.amount, currency: document.currency,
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
  # claim was released or settled meanwhile, its entry was edited, or the member no
  # longer sends it, in which case nothing may be sent.
  # Looking for a posting in QuickBooks counts as an attempt too.
  def attempt!(posting, request_body)
    posting.with_lock do
      raise ActiveRecord::RecordNotFound, "Settled meanwhile" unless posting.sending?
      # The last moment to notice. Repeats have #may_repeat? instead.
      raise ActiveRecord::RecordNotFound, "No longer sent" unless posting.handed_over? || still_sent?(posting)

      attempts = posting.attempts + 1
      posting.update!(
        request_body: posting.request_body || request_body,
        attempts: attempts,
        repeat_until: posting.repeat_until || REPEAT_FOR.from_now,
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
    posting.with_lock do
      # The member may have found it in QuickBooks meanwhile.
      next unless posting.sending?

      posting.update!(status: :rejected, next_attempt_at: nil, error_code: code, error_message: message)
      item.log!("rejected", posting: posting, level: "error", code: code, message: message)
    end
  end

  # QuickBooks refused a request that was sent before. An earlier sending may be
  # stored all the same, so the posting keeps its claims and is left to the
  # member. It is not repeated on its own again.
  def refused_repeat!(posting, code:, message:)
    posting.with_lock do
      next unless posting.sending?

      posting.update!(error_code: REPEAT_REFUSED, error_message: I18n.t("quickbooks_items.repeat_refused", message: message),
                      repeat_until: Time.current, cleared_to_repeat: false, next_attempt_at: LONGEST_PARKING.from_now)
      item.log!("needs_attention", posting: posting, level: "error", code: code, message: message)
      DebugLogEntry.capture(
        category: "provider_sync_error", level: "error", source: self.class.name, provider_key: "quickbooks",
        family: item.family, message: "QuickBooks refused a repeated posting",
        metadata: { quickbooks_item_id: item.id, quickbooks_posting_id: posting.id, code: code }
      )
    end
  end

  def postpone!(posting, code:, message:, retry_at: nil)
    # The member keeps reading why a repeat was refused, whatever a later
    # lookup runs into.
    said = posting.error_code == REPEAT_REFUSED ? {} : { error_code: code, error_message: message }
    posting.update!(**said, next_attempt_at: retry_at || posting.next_attempt_at)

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

  # Keeps an unanswered posting without repeating it: its account isn't sent any
  # more. QuickBooks may still hold it, so it is not refused either.
  def park!(posting, message:)
    item.log!("needs_attention", posting: posting, level: "warn", code: PARKED, message: message) unless posting.error_code == PARKED
    posting.update!(error_code: PARKED, error_message: message, next_attempt_at: LONGEST_PARKING.from_now)
  end

  # Whether an unanswered posting that could not be found in QuickBooks may be
  # sent again. If not, it is left for the member or the next run.
  #
  # @param alike [Boolean] QuickBooks holds a record that could be this one, with
  #   its mark edited away
  def may_repeat?(posting, alike:)
    current = QuickbooksItem.find(item.id)
    posting.with_lock do
      if !current.sending? || !posting.sending?
        false
      elsif !current.sends?(posting)
        park!(posting, message: I18n.t("quickbooks_items.parked"))
        false
      elsif posting.error_code == REPEAT_REFUSED
        posting.update!(next_attempt_at: LONGEST_PARKING.from_now)
        false
      elsif posting.cleared_to_repeat?
        posting.update!(cleared_to_repeat: false, repeat_until: REPEAT_FOR.from_now)
        true
      elsif removed?(posting)
        park!(posting, message: I18n.t("quickbooks_items.changed_unconfirmed"))
        false
      elsif alike || !posting.repeatable?
        park!(posting, message: I18n.t("quickbooks_items.unconfirmed"))
        false
      else
        true
      end
    end
  end

  # The member found an unanswered posting in QuickBooks. It keeps its claims, so
  # it is never sent again.
  def settle!(posting)
    posting.with_lock do
      next unless posting.sending? && posting.handed_over?

      posting.update!(status: :sent, cleared_to_repeat: false, next_attempt_at: nil, error_code: nil, error_message: nil)
      item.log!("settled", posting: posting)
    end
  end

  # Drops a posting QuickBooks said it did not store, so its entries are planned
  # afresh. One the member settled meanwhile stays.
  def discard!(posting)
    posting.with_lock { posting.destroy! if posting.sending? }
  rescue ActiveRecord::RecordNotFound
    # Released in the meantime.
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
        posting.update!(attempts: 0, next_attempt_at: nil, cleared_to_repeat: true, error_code: nil, error_message: nil)
        item.log!("retried", posting: posting)
      end
    end
  end

  # QuickBooks can't use the account behind `mapping`. That is one thing to fix,
  # not one per transaction, so everything that posts to it waits until
  # `recheck_at`, a new name, or the member's next manual sync.
  def hold!(posting, mapping, problem:, recheck_at: RECHECK_ACCOUNT_AFTER.from_now)
    mapping.update!(problem: problem, recheck_at: recheck_at)
    item.log!("account_problem", level: "error", message: problem, details: { mapping_key: mapping.key })
    item.postings.unsent.where(id: posting.id).delete_all
  end

  # QuickBooks said it stored nothing, for a reason that passes on its own, such as
  # a record someone has open. The transaction waits like any with an account
  # problem and is planned afresh, under a new request_id: repeated under the old
  # one, QuickBooks Desktop would only repeat its answer.
  def release!(posting, mapping, problem:, recheck_at:)
    hold!(posting, mapping, problem: problem, recheck_at: recheck_at)
    discard!(posting)
  end

  # When there is next something to send, or nil.
  def next_send_at
    return Time.current if item.planner.ready_count.positive?

    item.postings.unanswered.where(attempts: ...MAX_ATTEMPTS).minimum(Arel.sql("COALESCE(next_attempt_at, created_at)"))
  end

  private
    attr_reader :item

    # Whether planning the claimed entries again, with today's settings, gives
    # the same posting. Anything that changed them since the claim shows there.
    def still_sent?(posting)
      current = QuickbooksItem.find(item.id)
      return false unless current.sending?

      entry_ids = posting.posting_entries.pluck(:entry_id).sort
      current.planner(only: entry_ids, replacing: posting).documents.any? do |document|
        document.entries.map(&:id).sort == entry_ids &&
          [ document.kind, document.date, document.amount, document.currency ] == [ posting.kind, posting.date, posting.amount, posting.currency ] &&
          document.to_h_for_posting.stringify_keys == posting.document
      end
    end

    # Whether the member has taken one of its transactions out of Sure. An edited
    # one is still repeated, and then listed as changed.
    def removed?(posting)
      posting.posting_entries.any? do |claim|
        # A part of a split that came back keeps its old id; its whole stands for it.
        claim.relinked_at ? !Entry.exists?(claim.root_entry_id) : !Entry.exists?(id: claim.entry_id, excluded: false)
      end
    end

    def relink!(claims, root)
      whole = claims.one? && claims.first.entry_id == claims.first.root_entry_id && !root.split_parent?
      claims.each do |claim|
        claim.update!(root_entry_id: root.id, account_id: root.account_id, relinked_at: Time.current,
                      **(whole ? { entry_id: root.id, relinked_from: claim.entry_id } : {}))
      end
      # The wording of a member who has left stays with them.
      claims.map(&:quickbooks_posting).uniq.reject { |posting| posting.user_id == item.user_id }
        .each { |posting| posting.update!(document: posting.document.except("payee", "memo")) }
      item.log!("relinked", posting: claims.first.quickbooks_posting)
    end

    def claim_entry(posting, entry)
      posting.posting_entries.create!(
        quickbooks_item: item, entry_id: entry.id, root_entry_id: entry.parent_entry_id || entry.id,
        account_id: entry.account_id, category_id: entry.entryable.category_id, date: entry.date, amount: entry.amount,
        root_amount: (entry.parent_entry || entry).amount
      )
    end

    def retry_delay(attempts)
      [ FIRST_RETRY_AFTER * (2**(attempts - 1)), LONGEST_RETRY_AFTER ].min
    end
end
