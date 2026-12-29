# Sends a connection's postings to QuickBooks Online, one at a time.
class QuickbooksItem::OnlineCourier
  POSTINGS_PER_SYNC = 200
  RATE_LIMIT_PAUSE = 1.minute
  # Intuit saw this request id, or this DocNumber, before.
  ALREADY_SENT_CODES = %w[600 6140].freeze
  # The record names an account that was deleted, merged or made inactive.
  ACCOUNT_GONE_CODES = %w[610 2500].freeze

  def initialize(item)
    @item = item
  end

  def deliver
    outbox.each_posting(limit: POSTINGS_PER_SYNC) do |posting|
      # The member may disconnect, or switch sending off, while this runs.
      break unless item.reload.sending?

      send_posting(posting)
    end
  ensure
    outbox.release_unsent!
  end

  private
    attr_reader :item

    def outbox
      @outbox ||= item.outbox
    end

    # A failure that may not be about this posting stops the sync: the next one
    # would meet it too.
    def send_posting(posting)
      @posting = posting
      # Decided before #attempt! saves the request: was it sent before this run?
      repeat = posting.handed_over?
      if repeat
        # Looking counts as an attempt, so a lookup that keeps failing ends too.
        body = outbox.attempt!(posting, posting.request_body)
        record = find_record(posting)
        return confirm(posting, record) if record
        return unless outbox.may_repeat?(posting, alike: alike?(posting))
      else
        return reject_closed(posting) if closed?(posting)
        return outbox.release_unsent! unless still_sent?(posting)

        body = outbox.attempt!(posting, document_for(posting).to_json)
      end

      create(posting, body, repeat: repeat)
    rescue ActiveRecord::RecordNotFound
      # Settled, or no longer sent, since this run reached it.
      outbox.release_unsent!
    rescue QuickbooksItem::OnlineAccounts::SendingStopped, QuickbooksItem::OnlineAccounts::Renamed
      outbox.release_unsent!
    rescue QuickbooksItem::OnlineAccounts::Unusable => error
      outbox.hold!(posting, error.mapping, problem: error.message)
      stop_if_quickbooks_is_down(error)
    rescue Provider::QuickbooksOnline::Error => error
      raise unless posting.handed_over?

      retry_at = (error.retry_after&.seconds || RATE_LIMIT_PAUSE).from_now if error.type == :rate_limited
      outbox.postpone!(posting, code: error.code || error.type.to_s, message: error.message, retry_at: retry_at)
      raise
    end

    def still_sent?(posting)
      item.reload.sending? && item.sends?(posting)
    end

    # One account that can't be created shouldn't hold up the rest. A second one
    # in the same run means the trouble isn't the account.
    def stop_if_quickbooks_is_down(error)
      return unless error.is_a?(QuickbooksItem::OnlineAccounts::Unavailable)
      raise error.cause if @account_creation_failed

      @account_creation_failed = true
    end

    # Only a refused create proves that QuickBooks stored nothing. A refused
    # read, such as a lookup, does not, and nor does a refused repeat: the
    # sending before it may have been stored.
    def create(posting, body, repeat:)
      record = item.with_online_api { |api, token, realm| api.create(token, realm, entity(posting), body, request_id: posting.request_id) }
      confirm(posting, record)
    rescue Provider::QuickbooksOnline::Error => error
      raise unless error.refused?

      if ALREADY_SENT_CODES.include?(error.code)
        record = find_record(posting) or raise
        confirm(posting, record)
      elsif repeat
        outbox.refused_repeat!(posting, code: error.code, message: error.message)
      elsif ACCOUNT_GONE_CODES.include?(error.code) && accounts_changed?(posting)
        # QuickBooks stored nothing, so it is planned afresh with the right account.
        outbox.discard!(posting)
      elsif QuickbooksPosting.exists?(posting.id)
        outbox.reject!(posting, code: error.code, message: error.message)
      end
    end

    # Looks the posting's accounts up again. One that can't be used any more holds
    # back what posts to it.
    def accounts_changed?(posting)
      mappings = [ posting.account_mapping, posting.counter_mapping ]
      before = mappings.map(&:remote_id)
      accounts.forget(mappings)
      mappings.map { |mapping| accounts.id_for(mapping) } != before
    rescue QuickbooksItem::OnlineAccounts::Unusable => error
      outbox.hold!(posting, error.mapping, problem: error.message)
      outbox.discard!(posting)
      false
    end

    # Intuit doesn't say how long it remembers a request id, so before repeating
    # one, look for the record itself.
    def find_record(posting)
      where, match = QuickbooksItem::OnlineDocument.lookup(posting)
      records(posting, where).find(&match)
    end

    # Whether QuickBooks holds a record of that day and amount that Sure doesn't
    # know: maybe this one, with its number or note edited.
    def alike?(posting)
      ids = records(posting, "TxnDate = '#{posting.date.iso8601}'")
        .select { |record| QuickbooksItem::OnlineDocument.alike?(posting, record) }.map { |record| record["Id"] }
      (ids - item.postings.sent.where(remote_type: entity(posting), remote_id: ids).pluck(:remote_id)).any?
    end

    def records(posting, where)
      item.with_online_api { |api, token, realm| api.query_all(token, realm, entity(posting), where: where) }
    end

    def confirm(posting, record)
      outbox.confirm!(posting, remote_type: entity(posting), remote_id: record["Id"])
    end

    def entity(posting)
      QuickbooksItem::OnlineDocument.entity_for(posting)
    end

    def document_for(posting)
      QuickbooksItem::OnlineDocument.new(posting, accounts: accounts,
        multicurrency: preferences.dig("CurrencyPrefs", "MultiCurrencyEnabled") == true)
    end

    def accounts
      @accounts ||= QuickbooksItem::OnlineAccounts.new(item, still_wanted: -> { still_sent?(@posting) })
    end

    def closed?(posting)
      closed_through.present? && posting.date <= closed_through
    end

    def reject_closed(posting)
      outbox.reject!(posting, code: "closed", message: I18n.t("quickbooks_items.online.books_closed", date: I18n.l(closed_through, format: :long)))
    end

    # Not every QuickBooks plan reports it; QuickBooks then refuses such a posting itself.
    def closed_through
      preferences.dig("AccountingInfoPrefs", "BookCloseDate").presence&.to_date
    end

    def preferences
      @preferences ||= item.with_online_api { |api, token, realm| api.preferences(token, realm) }
    end
end
