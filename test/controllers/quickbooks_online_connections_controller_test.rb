require "test_helper"

class QuickbooksOnlineConnectionsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper, QuickbooksTestHelper

  setup do
    sign_in @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    Provider::QuickbooksOnline.any_instance.stubs(
      exchange_code: { access_token: "a", refresh_token: "r", expires_in: 3600 },
      company_info: { "CompanyName" => "Fresh Books" }, preferences: { "CurrencyPrefs" => { "HomeCurrency" => { "value" => "CAD" } } }
    )
  end

  test "offers to connect, a test company first" do
    get quickbooks_items_url

    assert_response :success
    assert_select "code", callback_quickbooks_online_connections_url
    assert_select "select option[selected][value=sandbox]"
  end

  test "connects a company through Intuit" do
    state = start_connecting
    assert_equal "https://appcenter.intuit.com/connect/oauth2", response.location.split("?").first

    assert_enqueued_with(job: SyncJob) do
      get callback_quickbooks_online_connections_url(code: "c", realmId: "77", state: state)
    end

    item = QuickbooksItem.find_by!(company_key: "sandbox:77")
    assert_redirected_to quickbooks_item_path(item)
    assert_not item.sending?
    assert_equal "CAD", item.currency
    get quickbooks_items_url
    assert_select "a[href=?]", quickbooks_item_path(item)
    get quickbooks_item_url(item)
    assert_response :success
  end

  test "says that sending carries on after a reconnect" do
    item = create_quickbooks_item(status: "requires_update")
    post reauthorize_quickbooks_online_connection_url(item)
    state = Rack::Utils.parse_query(URI.parse(response.location).query)["state"]

    get callback_quickbooks_online_connections_url(code: "c", realmId: item.realm_id, state: state)
    assert_equal I18n.t("quickbooks_online_connections.callback.reconnected"), flash[:notice]
    assert item.reload.sending?
  end

  test "refuses a callback it did not ask for, or that was used" do
    get callback_quickbooks_online_connections_url(code: "c", realmId: "77", state: "made-up")
    assert_redirected_to quickbooks_items_path

    state = start_connecting
    2.times { get callback_quickbooks_online_connections_url(code: "c", realmId: "77", state: state) }
    assert_redirected_to quickbooks_items_path
    assert_equal I18n.t("quickbooks_online_connections.callback.invalid_callback"), flash[:alert]
  end

  test "a declined sign-in leaves nothing connected or listed" do
    get callback_quickbooks_online_connections_url(error: "access_denied", state: start_connecting)

    assert_redirected_to quickbooks_items_path
    assert_empty QuickbooksItem.connected
    assert_empty QuickbooksItem.listed
  end

  test "connects no company whose currency is unknown" do
    Provider::QuickbooksOnline.any_instance.stubs(preferences: {})

    get callback_quickbooks_online_connections_url(code: "c", realmId: "77", state: start_connecting)

    assert_equal I18n.t("quickbooks_online_connections.callback.currency_unknown"), flash[:alert]
    assert_empty QuickbooksItem.connected
  end

  test "reports a failure at Intuit" do
    Provider::QuickbooksOnline.any_instance.stubs(:exchange_code).raises(Provider::QuickbooksOnline::Error.new("No answer", :no_answer))

    get callback_quickbooks_online_connections_url(code: "c", realmId: "77", state: start_connecting)

    assert_equal I18n.t("quickbooks_online_connections.callback.failed"), flash[:alert]
  end

  test "only the connection's member can reconnect it" do
    item = create_quickbooks_item(accounts: [], user: users(:family_member))

    post reauthorize_quickbooks_online_connection_url(item)
    assert_response :not_found

    item.update!(user: @user)
    post reauthorize_quickbooks_online_connection_url(item)
    assert_match %r{\Ahttps://appcenter\.intuit\.com/}, response.location
  end

  test "is for admins with preview features on" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))

    assert_no_difference(-> { QuickbooksItem.count }) { start_connecting }
    assert_redirected_to root_path
  end

  private
    def start_connecting
      post quickbooks_online_connections_url, params: { quickbooks_item: { client_id: "client", client_secret: "secret", environment: "sandbox" } }
      Rack::Utils.parse_query(URI.parse(response.location).query)["state"]
    end
end
