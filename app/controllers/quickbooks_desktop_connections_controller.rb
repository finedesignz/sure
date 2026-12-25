# Setting up the QuickBooks Web Connector for a connection.
class QuickbooksDesktopConnectionsController < ApplicationController
  layout "settings"

  before_action :require_admin!
  before_action :require_preview_features!
  before_action :set_quickbooks_item, only: %i[show update confirm_company recheck_accounts]

  # The setup file for the Web Connector.
  def show
    file = QuickbooksItem::Desktop::SetupFile.new(@quickbooks_item, service_url: quickbooks_web_connector_url, support_url: root_url)
    send_data file.to_xml, filename: file.filename, type: "application/xml"
  end

  def create
    @quickbooks_item = Current.family.quickbooks_items.new(
      user: Current.user, edition: "desktop", name: t("quickbooks_items.editions.desktop")
    )
    show_new_password
  end

  # A new password. Also connects a disconnected company again, on the same
  # record, so nothing it already sent goes out twice.
  def update
    show_new_password
  end

  # The member settles that a company file found in another place is the same one.
  def confirm_company
    flash_message = @quickbooks_item.confirm_company_moved!(params[:company_file]) ? { notice: t(".success") } : { alert: t(".refused") }
    redirect_to quickbooks_item_path(@quickbooks_item), **flash_message, status: :see_other
  end

  def recheck_accounts
    @quickbooks_item.recheck_accounts!(now: true)
    redirect_to quickbooks_item_path(@quickbooks_item), notice: t(".success"), status: :see_other
  end

  private
    def set_quickbooks_item
      @quickbooks_item = Current.family.quickbooks_items.desktop.where(user: Current.user).find(params[:id])
    end

    # Shown right here, without a redirect, so the password is stored nowhere.
    def show_new_password
      @password = @quickbooks_item.connect_web_connector!
      @breadcrumbs = [
        [ t("breadcrumbs.home"), root_path ],
        [ t("breadcrumbs.quickbooks"), quickbooks_items_path ],
        [ @quickbooks_item.name, nil ]
      ]
      no_store
      render :password
    end
end
