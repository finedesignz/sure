# Sends new transactions to QuickBooks: every connection that is set up, on the
# nightly schedule, or one, when a run had to pause.
class QuickbooksSyncJob < ApplicationJob
  queue_as :scheduled

  def perform(connection = nil)
    return QuickbooksConnection.send_all_later if connection.nil?

    connection.sync_later if connection.ready?
  end
end
