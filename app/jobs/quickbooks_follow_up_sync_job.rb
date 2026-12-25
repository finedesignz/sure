# Carries on a QuickBooks sync that had more to send than fits one run, failed,
# or has to repeat a request QuickBooks did not answer.
class QuickbooksFollowUpSyncJob < ApplicationJob
  queue_as :low_priority

  # Replaces the follow-up scheduled before, if any. Without that, every manual
  # or nightly sync would add another chain of follow-ups.
  def self.schedule(quickbooks_item, at:)
    at = at.change(usec: 0)
    quickbooks_item.update!(follow_up_at: at)
    set(wait_until: at).perform_later(quickbooks_item, at.to_i)
  end

  def perform(quickbooks_item, scheduled_for)
    return unless quickbooks_item.follow_up_at.to_i == scheduled_for && quickbooks_item.sending?

    quickbooks_item.sync_later
  end
end
