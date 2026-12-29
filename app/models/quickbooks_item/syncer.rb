class QuickbooksItem::Syncer
  RETRY_FAILED_SYNC_AFTER = 1.hour
  # In a day. Then it is up to the nightly sync, or the member.
  MAX_FAILED_SYNCS = 6

  def initialize(quickbooks_item)
    @quickbooks_item = quickbooks_item
  end

  def perform_sync(_sync)
    quickbooks_item.logs.expired.delete_all
    quickbooks_item.chart.prepare!
    # An edition without a courier is asked for its postings instead (Desktop).
    return unless quickbooks_item.sending? && quickbooks_item.courier

    quickbooks_item.courier.deliver
    follow_up_at(quickbooks_item.outbox.next_send_at)
  rescue => error
    quickbooks_item.log!("sync_failed", level: "error", code: error.class.name.demodulize, message: said_to_member(error))
    follow_up_at(RETRY_FAILED_SYNC_AFTER.from_now) unless keeps_failing?
    raise
  end

  def perform_post_sync
    # Nothing to do: a push changes no Sure balance.
  end

  private
    attr_reader :quickbooks_item

    # Intuit's own sign-in messages are English.
    def said_to_member(error)
      return error.message unless error.is_a?(Provider::QuickbooksOnline::Error) && error.reauthorize?

      I18n.t("quickbooks_items.sign_in_lost")
    end

    def keeps_failing?
      quickbooks_item.logs.where(event: "sync_failed", created_at: 1.day.ago..).count >= MAX_FAILED_SYNCS
    end

    def follow_up_at(time)
      return if time.nil? || !quickbooks_item.sending?

      QuickbooksFollowUpSyncJob.schedule(quickbooks_item, at: [ time, 1.minute.from_now ].max)
    end
end
