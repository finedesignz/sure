require "test_helper"

class QuickbooksConnectionsControllerTest < ActionDispatch::IntegrationTest
  include QuickbooksTestHelper

  setup do
    @user = users(:family_admin)
    @user.update!(preferences: @user.preferences.to_h.merge("preview_features_enabled" => true))
    sign_in @user
    Rails.configuration.x.quickbooks.stubs(client_id: "id", client_secret: "secret", environment: "sandbox")
  end

  test "is for admins who turned on preview features" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    get quickbooks_connection_url
    assert_redirected_to root_path

    sign_in users(:family_member)
    get quickbooks_connection_url
    assert_redirected_to accounts_path
  end

  test "says what is missing on an installation without Intuit keys" do
    Rails.configuration.x.quickbooks.stubs(client_id: nil)

    get quickbooks_connection_url
    assert_response :success
    assert_includes response.body, "QUICKBOOKS_CLIENT_ID"

    post connect_quickbooks_connection_url
    assert_redirected_to quickbooks_connection_url
  end

  test "connects through Intuit and comes back to the company" do
    post connect_quickbooks_connection_url
    location = URI(response.location)
    query = Rack::Utils.parse_query(location.query)
    assert_equal "appcenter.intuit.com", location.host
    assert_equal [ "com.intuit.quickbooks.accounting", callback_quickbooks_connection_url ], query.values_at("scope", "redirect_uri")

    company = quickbooks_company(accounts: [ [ "Checking", "Bank" ] ])
    company.expects(:exchange_code).with(code: "c", redirect_uri: callback_quickbooks_connection_url).returns(access_token: "a", refresh_token: "r", expires_in: 3600)
    get callback_quickbooks_connection_url(code: "c", realmId: "123", state: query["state"])

    assert_redirected_to quickbooks_connection_url
    connection = @user.family.quickbooks_connections.sole
    assert connection.connected?
    assert_equal [ "123", "Test Company", @user ], [ connection.realm_id, connection.company_name, connection.user ]
  end

  test "a callback nobody asked for connects nothing" do
    post connect_quickbooks_connection_url
    [ { state: "forged", code: "c", realmId: "1" }, { code: "c", realmId: "1" } ].each do |params|
      get callback_quickbooks_connection_url(params)
      assert_redirected_to quickbooks_connection_url
    end

    assert_empty @user.family.quickbooks_connections
  end

  test "shows the setup, what was refused or changed, and the log" do
    connection = quickbooks_connection(accounts: [ accounts(:depository) ], company_name: "Test Company", remote_accounts: [ { "Id" => "1", "Name" => "Checking", "AccountType" => "Bank" } ])
    posting = { account_id: accounts(:depository).id, request_id: SecureRandom.uuid, resource: "Purchase", kind: "expense", digest: "x", date: Date.new(2020, 3, 14), amount: 10 }
    connection.postings.create!(entry_id: SecureRandom.uuid, status: "failed", description: "Refused lunch", error: "Period closed", **posting)
    connection.postings.create!(entry_id: SecureRandom.uuid, status: "posted", description: "Edited lunch", changed_at: Time.current, **posting)
    connection.syncs.create!(status: "completed", sync_stats: { "posted" => 3, "uncategorized" => 2 })

    get quickbooks_connection_url

    assert_response :success
    [ "Test Company", "Refused lunch", "Period closed", "Edited lunch", "3 sent · 2 waiting for a category" ].each { |text| assert_includes response.body, text }
    assert_select "input[type=checkbox][value=?][checked]", accounts(:depository).id
  end

  test "never names a transaction of an account the member cannot open" do
    connection = quickbooks_connection(accounts: [ accounts(:depository) ])
    private_account = @user.family.accounts.create!(name: "Theirs", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_member))
    private_account.account_shares.destroy_all
    entry = private_account.entries.create!(name: "Secret", date: Date.new(2020, 3, 14), amount: 10, currency: "USD", entryable: Transaction.new)
    connection.postings.create!(entry_id: entry.id, account_id: private_account.id, status: "failed", description: "Secret", error: "No", request_id: SecureRandom.uuid,
                                resource: "Purchase", kind: "expense", digest: "x", date: entry.date, amount: 10)

    [ -> { }, -> { entry.destroy! } ].each do |change|
      change.call
      get quickbooks_connection_url

      assert_response :success
      assert_not_includes response.body, "Secret"
    end
  end

  test "another admin sees the connection and can end it, but not choose what it sends" do
    connection = quickbooks_connection(user: users(:family_member), accounts: [ accounts(:depository) ], company_name: "Test Company")

    get quickbooks_connection_url
    assert_response :success
    assert_includes response.body, "Test Company"
    assert_select "input[name=?]", "quickbooks_connection[start_on]", count: 0

    patch quickbooks_connection_url, params: { quickbooks_connection: { start_on: "2019-01-01" } }
    assert_equal Date.new(2020, 3, 1), connection.reload.start_on

    QuickbooksConnection.any_instance.stubs(:provider).returns(nil)
    delete quickbooks_connection_url
    assert connection.reload.disconnected?
  end

  test "says what the first run would send" do
    accounts(:depository).entries.destroy_all
    accounts(:depository).entries.create!(name: "Lunch", date: Date.new(2020, 3, 14), amount: 10, currency: "USD", entryable: Transaction.new(category: categories(:food_and_drink)))
    accounts(:depository).entries.create!(name: "Mystery", date: Date.new(2020, 3, 15), amount: 10, currency: "USD", entryable: Transaction.new)
    quickbooks_connection(accounts: [ accounts(:depository) ])

    get quickbooks_connection_url

    assert_includes response.body, "1 transaction is ready to send"
    assert_includes response.body, "1 waiting for a category"
  end

  test "marks a change as corrected" do
    connection = quickbooks_connection(accounts: [ accounts(:depository) ])
    posting = connection.postings.create!(entry_id: SecureRandom.uuid, account_id: accounts(:depository).id, status: "posted", description: "Edited", changed_at: Time.current, current_digest: "y",
                                          request_id: SecureRandom.uuid, resource: "Purchase", kind: "expense", digest: "x", date: Date.new(2020, 3, 14), amount: 10)

    patch corrected_posting_quickbooks_connection_url(posting)

    assert_redirected_to quickbooks_connection_url
    assert_nil posting.reload.changed_at
  end

  test "a lapsed sign-in is told on every page to the admin who connected" do
    quickbooks_connection(accounts: [ accounts(:depository) ], status: "requires_update")

    get root_url
    assert_includes response.body, I18n.t("quickbooks_connections.lapsed_banner.message")

    get settings_preferences_url
    assert_includes response.body, I18n.t("quickbooks_connections.lapsed_banner.message")
  end

  test "saves the setup, sends and disconnects" do
    connection = quickbooks_connection(accounts: [], start_on: nil)
    post sync_quickbooks_connection_url
    assert_empty connection.syncs

    patch quickbooks_connection_url, params: { quickbooks_connection: { start_on: "2020-03-01", send_uncategorized: "1", account_ids: [ "", accounts(:depository).id ] } }
    assert connection.reload.ready?
    assert connection.send_uncategorized?

    assert_difference -> { connection.syncs.count } do
      post sync_quickbooks_connection_url
    end

    QuickbooksConnection.any_instance.stubs(:provider).returns(nil)
    delete quickbooks_connection_url
    assert connection.reload.disconnected?
  end
end
