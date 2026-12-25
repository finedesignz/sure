# Carries on a QuickBooks sync that had more to send than fits one run, or that
# has to repeat a request QuickBooks did not answer.
class QuickbooksFollowUpSyncJob < ApplicationJob
  queue_as :low_priority

  def perform(quickbooks_item)
    quickbooks_item.sync_later if quickbooks_item.sending?
  end
end
