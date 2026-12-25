# Sends a connection's postings to QuickBooks Online, one at a time.
class QuickbooksItem::OnlineCourier
  POSTINGS_PER_SYNC = 200
  RATE_LIMIT_PAUSE = 1.minute
  # Intuit saw this request id, or this DocNumber, before.
  ALREADY_SENT_CODES = %w[600 6140].freeze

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
      if posting.handed_over?
        return if confirm_if_stored(posting)
        return outbox.park!(posting, message: I18n.t("quickbooks_items.online.parked")) unless chosen?(posting)
        return outbox.ask_member!(posting) unless posting.repeatable?

        body = posting.request_body
      else
        return reject_closed(posting) if closed?(posting)

        body = document_for(posting).to_json
        # Getting here may have taken several calls to QuickBooks.
        return outbox.release_unsent! unless item.reload.sending? && chosen?(posting)
      end

      create(posting, outbox.attempt!(posting, body))
    rescue QuickbooksItem::OnlineAccounts::Unusable => error
      outbox.hold!(posting, error.mapping, problem: error.message)
      stop_if_quickbooks_is_down(error)
    rescue Provider::QuickbooksOnline::Error => error
      raise unless posting.handed_over?

      retry_at = (error.retry_after&.seconds || RATE_LIMIT_PAUSE).from_now if error.type == :rate_limited
      outbox.postpone!(posting, code: error.code || error.type.to_s, message: error.message, retry_at: retry_at)
      raise
    end

    # Not finding it is no proof: someone may have changed the note it is known by.
    def chosen?(posting)
      (posting.posting_entries.pluck(:account_id) - item.enabled_account_ids).empty?
    end

    # One account that can't be created shouldn't hold up the rest. A second one
    # in the same run means the trouble isn't the account.
    def stop_if_quickbooks_is_down(error)
      return unless error.is_a?(QuickbooksItem::OnlineAccounts::Unavailable)
      raise error.cause if @account_creation_failed

      @account_creation_failed = true
    end

    # Only a refused create proves that QuickBooks stored nothing. A refused
    # read, such as a lookup, does not.
    def create(posting, body)
      record = item.with_online_api { |api, token, realm| api.create(token, realm, entity(posting), body, request_id: posting.request_id) }
      confirm(posting, record)
    rescue Provider::QuickbooksOnline::Error => error
      raise unless error.refused?

      if ALREADY_SENT_CODES.include?(error.code)
        confirm_if_stored(posting) || raise
      else
        outbox.reject!(posting, code: error.code, message: error.message)
      end
    end

    # Intuit doesn't say how long it remembers a request id, so before repeating
    # one, look for the record itself.
    def confirm_if_stored(posting)
      where, match = QuickbooksItem::OnlineDocument.lookup(posting)
      record = item.with_online_api { |api, token, realm| api.query_all(token, realm, entity(posting), where: where) }.find(&match)
      confirm(posting, record) if record
      record.present?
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
      @accounts ||= QuickbooksItem::OnlineAccounts.new(item)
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
