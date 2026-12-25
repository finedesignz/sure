class QuickbooksItem::Syncer
  def initialize(quickbooks_item)
    @quickbooks_item = quickbooks_item
  end

  def perform_sync(_sync)
    quickbooks_item.logs.expired.delete_all
    quickbooks_item.chart.prepare!
    # An edition without a courier is asked for its postings instead (Desktop).
    return unless quickbooks_item.sending? && quickbooks_item.courier

    quickbooks_item.courier.deliver
    follow_up
  rescue => error
    quickbooks_item.log!("sync_failed", level: "error", code: error.class.name.demodulize, message: error.message)
    raise
  end

  def perform_post_sync
    # Nothing to do: a push changes no Sure balance.
  end

  private
    attr_reader :quickbooks_item

    def follow_up
      next_send_at = quickbooks_item.outbox.next_send_at
      return if next_send_at.nil? || !quickbooks_item.sending?

      QuickbooksFollowUpSyncJob.set(wait_until: [ next_send_at, 1.minute.from_now ].max).perform_later(quickbooks_item)
    end
end
