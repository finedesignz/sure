require "test_helper"

class QuickbooksItem::OnlineTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  TOKENS = { access_token: "access-2", refresh_token: "refresh-2", expires_in: 3600 }.freeze

  setup { @item = create_quickbooks_item }

  test "keeps a valid token, and stores the refresh token Intuit replaces" do
    assert_equal "access-1", token_used

    @item.update!(access_token_expires_at: 1.minute.from_now)
    Provider::QuickbooksOnline.any_instance.expects(:refresh).with("refresh-1").once.returns(TOKENS)

    assert_equal "access-2", token_used
    assert_equal "refresh-2", @item.reload.refresh_token
  end

  test "refreshes once when Intuit refuses a token" do
    Provider::QuickbooksOnline.any_instance.expects(:refresh).once.returns(TOKENS)
    tokens = []

    @item.with_online_api do |_api, token, realm|
      tokens << [ token, realm ]
      raise error(:unauthorized) if tokens.one?
    end

    assert_equal [ [ "access-1", "4620816365" ], [ "access-2", "4620816365" ] ], tokens
    assert @item.good?
  end

  test "asks to reconnect when the authorization is gone" do
    Provider::QuickbooksOnline.any_instance.stubs(:refresh).raises(error(:invalid_grant))
    @item.update!(access_token_expires_at: 1.minute.ago)

    assert_raises(Provider::QuickbooksOnline::Error) { token_used }

    assert @item.reload.requires_update?
    assert_not @item.sending?
  end

  test "does not ask to reconnect over a passing failure" do
    assert_raises(Provider::QuickbooksOnline::Error) { @item.with_online_api { raise error(:no_answer) } }

    assert @item.reload.good?
  end

  test "authorizing records the company and leaves sending off" do
    item = new_connection
    stub_company(name: "Fresh Books", currency: "CAD")

    assert_equal item, authorize(item, realm: "77")
    assert_equal [ "sandbox:77", "Fresh Books", "CAD", true, false ],
                 [ item.company_key, item.name, item.home_currency, item.connected?, item.sending_enabled? ]
  end

  test "reconnecting a company carries on with its record of what was sent" do
    create_settled_transaction
    @item.outbox.next_postings(limit: 1)
    Provider::QuickbooksOnline.any_instance.stubs(:revoke)
    @item.disconnect!
    item = new_connection
    stub_company

    connection = authorize(item, realm: "4620816365")

    assert_equal @item, connection
    assert_not QuickbooksItem.exists?(item.id)
    assert_equal 1, connection.postings.count
    assert_equal "access-2", connection.access_token
    assert connection.connected?
  end

  test "will not reconnect to a different company or take over another member's" do
    stub_company
    assert_raises(QuickbooksItem::Online::CompanyMismatch) { authorize(@item, realm: "99") }

    let_manage_quickbooks(users(:family_member))
    @item.update!(user: users(:family_member))
    assert_raises(QuickbooksItem::Online::CompanyMismatch) { authorize(new_connection, realm: "4620816365") }
  end

  test "adopts the connection of a member who left, paused" do
    create_settled_transaction
    @item.outbox.next_postings(limit: 1)
    @item.update_columns(user_id: nil)
    stub_company

    connection = authorize(new_connection, realm: "4620816365")

    assert_equal [ @item, users(:family_admin), false ], [ connection, connection.user, connection.sending_enabled? ]
    assert_empty connection.enabled_account_ids
    assert_equal 1, connection.postings.count
  end

  test "the same realm number in a live company is another company" do
    item = new_connection(environment: "production")
    stub_company

    assert_equal item, authorize(item, realm: "4620816365")
    assert_equal "production:4620816365", item.company_key
  end

  test "disconnecting forgets the tokens even if Intuit does not answer" do
    Provider::QuickbooksOnline.any_instance.expects(:revoke).with("refresh-1").raises(error(:no_answer))

    @item.disconnect!

    assert_equal [ nil, nil ], [ @item.reload.access_token, @item.refresh_token ]
    assert_not @item.connected?
  end

  test "encrypts its secrets" do
    skip "Encryption not configured" unless QuickbooksItem.encryption_ready?

    assert_equal %i[access_token client_secret refresh_token], QuickbooksItem.encrypted_attributes.to_a.sort
  end

  private
    def token_used
      @item.with_online_api { |_api, token, _realm| token }
    end

    def new_connection(environment: "sandbox")
      families(:dylan_family).quickbooks_items.create!(user: users(:family_admin), edition: "online", name: "QuickBooks Online",
        environment: environment, client_id: "client", client_secret: "secret")
    end

    def authorize(item, realm:)
      item.complete_online_authorization!(code: "c", realm_id: realm, redirect_uri: "https://sure.test/callback")
    end

    def stub_company(name: "Test Company", currency: "USD")
      Provider::QuickbooksOnline.any_instance.stubs(
        exchange_code: TOKENS, company_info: { "CompanyName" => name },
        preferences: { "CurrencyPrefs" => { "HomeCurrency" => { "value" => currency } } }
      )
    end

    def error(type)
      Provider::QuickbooksOnline::Error.new("Failed", type)
    end
end
