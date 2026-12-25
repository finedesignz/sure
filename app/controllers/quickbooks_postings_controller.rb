class QuickbooksPostingsController < ApplicationController
  before_action :require_admin!
  before_action :require_preview_features!

  def retry
    item = Current.family.quickbooks_items.where(user: Current.user).find(params[:quickbooks_item_id])
    item.outbox.retry!(item.visible_postings.find(params[:id]))
    item.sync_later if item.sending?

    redirect_to quickbooks_item_path(item), notice: t(".success"), status: :see_other
  end
end
