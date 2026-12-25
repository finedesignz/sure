# Setting up the QuickBooks Web Connector for a connection.
class QuickbooksDesktopConnectionsController < ApplicationController
  layout "settings"

  before_action :require_admin!
  before_action :require_preview_features!
  before_action :set_quickbooks_item, only: %i[show update]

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
