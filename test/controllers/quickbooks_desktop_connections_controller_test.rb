require "test_helper"

class QuickbooksDesktopConnectionsControllerTest < ActionDispatch::IntegrationTest
  include QuickbooksDesktopTestHelper

  setup do
    sign_in @user = users(:family_admin)
    enable_preview(@user)
  end

  test "offers the desktop edition" do
    get quickbooks_items_url

    assert_response :success
    assert_select "form[action=?][data-turbo=false]", quickbooks_desktop_connections_path
  end

  test "connects and shows the password once" do
    assert_difference -> { @user.family.quickbooks_items.desktop.count } do
      post quickbooks_desktop_connections_url
    end

    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    item = @user.family.quickbooks_items.desktop.sole
    password = css_select("code").sole.text
    assert_equal item, QuickbooksItem.authenticate_web_connector(item.web_connector_username, password)
    assert_not item.attributes.value?(password)
    assert_not item.sending_enabled?
    assert item.mappings.exists?(kind: "bank")

    get quickbooks_item_url(item)
    assert_response :success
    assert_no_match password, response.body
    assert_select "a[href=?]", quickbooks_desktop_connection_path(item)
  end

  test "downloads the setup file" do
    item = create_desktop_item

    get quickbooks_desktop_connection_url(item)

    assert_response :success
    assert_match(/attachment; filename="\w+\.qwc"/, response.headers["Content-Disposition"])
    file = Nokogiri::XML(response.body) { |config| config.strict }.root
    values = file.elements.to_h { |element| [ element.name, element.text.strip ] }
    assert_equal "QBWCXML", file.name
    assert_equal [ quickbooks_web_connector_url, item.web_connector_username, "QBFS", "30", "false" ],
                 values.values_at("AppURL", "UserName", "QBType", "Scheduler", "IsReadOnly")
    assert_equal item.web_connector_file_id, values["FileID"]
    [ "OwnerID", "FileID" ].each { |id| assert_match(/\A\{[0-9A-F-]{36}\}\z/, values[id]) }
    assert_equal URI(values["AppURL"]).host, URI(values["AppSupport"]).host
    assert_no_match @password, response.body
  end

  test "a new password replaces the old one" do
    item = create_desktop_item

    patch quickbooks_desktop_connection_url(item)

    assert_response :success
    assert_nil QuickbooksItem.authenticate_web_connector(item.web_connector_username, @password)
    assert QuickbooksItem.authenticate_web_connector(item.web_connector_username, css_select("code").sole.text)
  end

  test "reconnecting keeps the record of what was sent" do
    item = create_desktop_item
    create_settled_transaction
    item.outbox.next_postings(limit: 1)
    item.disconnect!

    get quickbooks_items_url
    assert_match I18n.t("quickbooks_items.connect_desktop.reconnect_instead"), response.body
    get quickbooks_item_url(item)
    assert_response :success

    assert_no_difference [ -> { QuickbooksItem.count }, -> { QuickbooksPosting.count } ] do
      patch quickbooks_desktop_connection_url(item)
    end
    assert item.reload.connected?
    assert_not item.sending_enabled?
  end

  test "is only for the admin whose connection it is, with preview features on" do
    item = create_desktop_item
    other = users(:family_member)
    enable_preview(other)
    sign_in other
    post quickbooks_desktop_connections_url
    assert_redirected_to accounts_path

    other.update!(role: "admin")
    get quickbooks_desktop_connection_url(item)
    assert_response :not_found
    patch quickbooks_desktop_connection_url(item)
    assert_response :not_found

    sign_in @user
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    assert_no_difference -> { QuickbooksItem.count } do
      post quickbooks_desktop_connections_url
    end
    assert_redirected_to root_path
  end

  private
    def enable_preview(user)
      user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    end
end
