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

  test "offers Sync now only where Sure can push" do
    desktop, online = create_desktop_item, create_quickbooks_item

    get quickbooks_item_url(desktop)
    assert_select "form[action=?]", sync_quickbooks_item_path(desktop), count: 0
    get quickbooks_item_url(online)
    assert_select "form[action=?]", sync_quickbooks_item_path(online)
  end

  test "has accounts with a problem checked again" do
    item = create_desktop_item
    button = "form[action=?]", recheck_accounts_quickbooks_desktop_connection_path(item)
    get quickbooks_item_url(item)
    assert_select(*button, count: 0)

    mapping = item.mappings.first
    mapping.update!(problem: "Inactive", recheck_at: 1.day.from_now)
    get quickbooks_item_url(item)
    assert_select(*button)

    post recheck_accounts_quickbooks_desktop_connection_url(item)
    assert_redirected_to quickbooks_item_path(item)
    assert_nil mapping.reload.problem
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

  test "sending can't be switched on before the company is known" do
    item = create_desktop_item
    item.update!(sending_enabled: false)

    patch quickbooks_item_url(item), params: { quickbooks_item: { sending_enabled: "1" } }
    assert_response :unprocessable_entity
    assert_not item.reload.sending_enabled?

    item.update!(company_key: "books")
    patch quickbooks_item_url(item), params: { quickbooks_item: { sending_enabled: "1" } }
    assert item.reload.sending_enabled?
  end

  test "a new password ends the run under the old one" do
    item = create_desktop_item
    ticket = QuickbooksWebConnectorSession.start!(item, postings_total: 0)

    patch quickbooks_desktop_connection_url(item)

    assert_nil QuickbooksWebConnectorSession.find_by_ticket(ticket)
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

  test "the member confirms that a company file was moved" do
    item = create_desktop_item(company_key: "books", company_file: 'C:\old.qbw', name: "Books")
    item.update!(pending_company_name: "Books", pending_company_file: 'D:\new.qbw')

    get quickbooks_item_url(item)
    assert_match "belongs to", response.body
    assert_select "form[action=?] input[name=company_file]", confirm_company_quickbooks_desktop_connection_path(item)

    post confirm_company_quickbooks_desktop_connection_url(item), params: { company_file: 'E:\other.qbw' }
    assert_equal I18n.t("quickbooks_desktop_connections.confirm_company.refused"), flash[:alert]

    post confirm_company_quickbooks_desktop_connection_url(item), params: { company_file: 'D:\new.qbw' }
    assert_redirected_to quickbooks_item_path(item)
    assert_equal 'D:\new.qbw', item.reload.company_file
  end

  test "the member corrects the currency of a company with only one" do
    item = create_desktop_item(company_key: "books", company_file: 'C:\books.qbw', name: "Books")

    get quickbooks_item_url(item)
    assert_select "select[name=?]", "quickbooks_item[home_currency]"

    patch quickbooks_item_url(item), params: { quickbooks_item: { start_date: item.start_date, home_currency: "CAD" } }
    assert_equal "CAD", item.reload.currency

    patch quickbooks_item_url(item), params: { quickbooks_item: { start_date: item.start_date, home_currency: "nonsense" } }
    assert_equal "CAD", item.reload.currency

    item.update!(home_currency: "USD", home_currency_from_company: true)
    get quickbooks_item_url(item)
    assert_select "select[name=?]", "quickbooks_item[home_currency]", count: 0
    patch quickbooks_item_url(item), params: { quickbooks_item: { start_date: item.start_date, home_currency: "CAD" } }
    assert_equal "USD", item.reload.currency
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
    %i[confirm_company recheck_accounts].each do |action|
      post url_for(controller: "quickbooks_desktop_connections", action: action, id: item)
      assert_response :not_found
    end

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
