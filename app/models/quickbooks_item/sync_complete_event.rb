class QuickbooksItem::SyncCompleteEvent
  def initialize(quickbooks_item)
    @quickbooks_item = quickbooks_item
  end

  def broadcast
    @quickbooks_item.family.broadcast_sync_complete
  end
end
