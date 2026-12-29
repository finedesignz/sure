class QuickbooksItemsController < ApplicationController
  layout "settings"

  before_action :require_admin!
  before_action :require_preview_features!
  before_action :set_quickbooks_item, only: %i[show update destroy sync update_mappings]
  before_action :set_breadcrumbs, only: %i[index show]

  def index
    @quickbooks_items = quickbooks_items.listed.ordered
  end

  def show
    prepare_show
  end

  def update
    if @quickbooks_item.update_settings(settings_params.to_h, account_ids: params.dig(:quickbooks_item, :account_ids))
      redirect_to quickbooks_item_path(@quickbooks_item), notice: t(".success"), status: :see_other
    else
      render_invalid
    end
  end

  def update_mappings
    if @quickbooks_item.rename_mappings(mapping_params.to_h)
      redirect_to quickbooks_item_path(@quickbooks_item), notice: t(".success"), status: :see_other
    else
      render_invalid
    end
  end

  def sync
    @quickbooks_item.recheck_accounts!(now: true)
    @quickbooks_item.sync_later if @quickbooks_item.connected? && !@quickbooks_item.syncing?
    redirect_to quickbooks_item_path(@quickbooks_item), notice: t(".success"), status: :see_other
  end

  def destroy
    @quickbooks_item.disconnect!
    redirect_to quickbooks_items_path, notice: t(".success"), status: :see_other
  end

  private
    # Only the member a connection sends for sees it: it names their accounts,
    # which other admins may not have been given.
    def quickbooks_items
      Current.family.quickbooks_items.where(user: Current.user)
    end

    def set_quickbooks_item
      @quickbooks_item = quickbooks_items.find(params[:id])
    end

    def prepare_show
      planner = @quickbooks_item.planner
      @ready_count = planner.ready_count
      @waiting = planner.waiting
      @accounts = @quickbooks_item.selectable_accounts.alphabetically
      @enabled_account_ids = @quickbooks_item.enabled_account_ids.to_set
      @mappings = @quickbooks_item.visible_mappings.ordered
      @problems = @quickbooks_item.visible_postings.needs_attention.recent.limit(50)
      @changed_postings = @quickbooks_item.visible_postings.changed_since_sent.recent.limit(50)
      @relinked_pagy, @relinked_postings = pagy(@quickbooks_item.visible_postings.relinked.recent, limit: safe_per_page, page_param: :relinked_page)
      @returned_names = QuickbooksPostingEntry.returned_names(@relinked_postings)
      @logs = @quickbooks_item.visible_logs.recent.includes(:posting).limit(50)
    end

    def render_invalid
      flash.now[:alert] = @quickbooks_item.errors.full_messages.to_sentence
      set_breadcrumbs
      prepare_show
      render :show, status: :unprocessable_entity
    end

    def set_breadcrumbs
      @breadcrumbs = [
        [ t("breadcrumbs.home"), root_path ],
        [ t("breadcrumbs.quickbooks"), @quickbooks_item ? quickbooks_items_path : nil ],
        ([ @quickbooks_item.name_in_database, nil ] if @quickbooks_item)
      ].compact
    end

    def settings_params
      permitted = %i[start_date send_uncategorized sending_enabled]
      permitted << :home_currency if @quickbooks_item.currency_correctable?
      params.require(:quickbooks_item).permit(permitted)
    end

    def mapping_params
      params.fetch(:mappings, {}).permit(*@quickbooks_item.visible_mappings.ids)
    end
end
