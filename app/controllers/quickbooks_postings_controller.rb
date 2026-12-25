class QuickbooksPostingsController < ApplicationController
  before_action :require_admin!
  before_action :require_preview_features!
  before_action :set_posting

  def retry
    @quickbooks_item.outbox.retry!(@posting)
    finish
  end

  # The member found it in QuickBooks.
  def settle
    @quickbooks_item.outbox.settle!(@posting)
    finish
  end

  # Sends a transaction Sure took for one it had sent before.
  def unlink
    @quickbooks_item.outbox.unlink!(@posting)
    finish
  end

  private
    def set_posting
      @quickbooks_item = Current.family.quickbooks_items.where(user: Current.user).find(params[:quickbooks_item_id])
      @posting = @quickbooks_item.visible_postings.find(params[:id])
    end

    def finish
      @quickbooks_item.sync_later if @quickbooks_item.sending?
      redirect_to quickbooks_item_path(@quickbooks_item), notice: t(".success"), status: :see_other
    end
end
