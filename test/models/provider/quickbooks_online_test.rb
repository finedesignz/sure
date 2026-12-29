require "test_helper"

# Responses follow the shapes in Intuit's API reference.
class Provider::QuickbooksOnlineTest < ActiveSupport::TestCase
  BASE = "https://sandbox-quickbooks.api.intuit.com/v3/company/42".freeze
  JSON_HEADERS = { "Content-Type" => "application/json" }.freeze

  setup do
    @provider = Provider::QuickbooksOnline.new(client_id: "client", client_secret: "secret", environment: "sandbox")
  end

  test "sends the member to Intuit with the accounting scope and state" do
    url = URI.parse(@provider.authorization_url(redirect_uri: "https://sure.test/callback", state: "abc"))
    query = Rack::Utils.parse_query(url.query)

    assert_equal "appcenter.intuit.com", url.host
    assert_equal [ "client", "code", "com.intuit.quickbooks.accounting", "https://sure.test/callback", "abc" ],
                 query.values_at("client_id", "response_type", "scope", "redirect_uri", "state")
  end

  test "exchanges a code with the app's credentials" do
    stub_request(:post, Provider::QuickbooksOnline::TOKEN_URL)
      .with(basic_auth: %w[client secret], body: { grant_type: "authorization_code", code: "c", redirect_uri: "https://sure.test/callback" })
      .to_return(status: 200, headers: JSON_HEADERS, body: { access_token: "a", refresh_token: "r", expires_in: 3600, token_type: "bearer" }.to_json)

    assert_equal({ access_token: "a", refresh_token: "r", expires_in: 3600 },
                 @provider.exchange_code(code: "c", redirect_uri: "https://sure.test/callback"))
  end

  test "a dead refresh token means connecting again" do
    stub_request(:post, Provider::QuickbooksOnline::TOKEN_URL)
      .to_return(status: 400, headers: JSON_HEADERS, body: { error: "invalid_grant" }.to_json)

    assert raises_error { @provider.refresh("old") }.reauthorize?
  end

  test "creates a record under its request id" do
    request = stub_request(:post, "#{BASE}/purchase?minorversion=75&requestid=req-1")
      .with(body: { "PaymentType" => "Cash" }.to_json, headers: { "Authorization" => "Bearer token" })
      .to_return(status: 200, headers: JSON_HEADERS, body: { Purchase: { Id: "247", SyncToken: "0" }, time: "x" }.to_json)

    assert_equal "247", create["Id"]
    assert_requested request
  end

  test "a validation fault is a refusal, with status 400 or 200" do
    [ 400, 200 ].each do |status|
      stub_create(status: status, body: fault("6210", "ValidationFault"))
      error = raises_error { create }
      assert_equal [ true, "6210", "Detail 6210" ], [ error.refused?, error.code, error.message ]
    end
  end

  test "no other failure is taken for a refusal" do
    [
      { status: 500, body: fault("10000", "SystemFault") },
      { status: 503, body: "<html>" },
      { status: 400, body: "<html>" },
      { status: 200, body: "{}" },
      { status: 200, body: { Purchase: {} }.to_json },
      { status: 401, body: fault("3200", "AuthenticationFault") },
      { status: 403, body: fault("120", "AuthorizationFault") },
      { status: 429, body: "" }
    ].each do |response|
      stub_create(**response)
      assert_not raises_error { create }.refused?, response.inspect
    end

    stub_request(:post, /purchase/).to_timeout
    assert_equal :no_answer, raises_error { create }.type
  end

  test "reads every page of a query" do
    stub_request(:get, "#{BASE}/query").with(query: hash_including("query" => /startposition 1 /))
      .to_return(status: 200, headers: JSON_HEADERS, body: { QueryResponse: { Account: Array.new(1000) { |i| { Id: i.to_s } } } }.to_json)
    stub_request(:get, "#{BASE}/query").with(query: hash_including("query" => /startposition 1001 /))
      .to_return(status: 200, headers: JSON_HEADERS, body: { QueryResponse: { Account: [ { Id: "last" } ] } }.to_json)

    assert_equal 1001, @provider.query_all("token", "42", "Account", where: "Active in (true, false)").size
  end

  test "escapes quotes in a condition" do
    assert_equal "'Adam\\'s \\\\ Shop'", Provider::QuickbooksOnline.quote("Adam's \\ Shop")
  end

  private
    def create
      @provider.create("token", "42", "Purchase", { "PaymentType" => "Cash" }.to_json, request_id: "req-1")
    end

    def stub_create(status:, body:)
      stub_request(:post, /purchase/).to_return(status: status, body: body, headers: JSON_HEADERS)
    end

    def fault(code, type)
      { Fault: { Error: [ { Message: "Message", Detail: "Detail #{code}", code: code, element: "" } ], type: type }, time: "x" }.to_json
    end

    def raises_error(&block)
      assert_raises(Provider::QuickbooksOnline::Error, &block)
    end
end
