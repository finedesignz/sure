require "test_helper"

# Responses are the samples in Intuit's API reference.
class Provider::QuickbooksOnlineTest < ActiveSupport::TestCase
  API = "https://sandbox-quickbooks.api.intuit.com/v3/company/123".freeze
  TOKEN_URL = Provider::QuickbooksOnline::TOKEN_URL

  setup do
    @provider = Provider::QuickbooksOnline.new(client_id: "id", client_secret: "secret", environment: "sandbox")
    @provider.stubs(:sleep)
  end

  test "exchanges a code with basic authentication" do
    stub_request(:post, TOKEN_URL)
      .with(basic_auth: %w[id secret], body: { grant_type: "authorization_code", code: "c", redirect_uri: "https://app.test/cb" })
      .to_return(status: 200, body: { token_type: "bearer", expires_in: 3600, refresh_token: "r", x_refresh_token_expires_in: 8640000, access_token: "a" }.to_json)

    assert_equal({ access_token: "a", refresh_token: "r", expires_in: 3600 }, @provider.exchange_code(code: "c", redirect_uri: "https://app.test/cb"))
  end

  test "a dead refresh token is told apart from an outage" do
    stub_request(:post, TOKEN_URL).to_return({ status: 400, body: { error: "invalid_grant" }.to_json }, { status: 503, body: "" })

    assert_equal %i[invalid_grant unavailable], Array.new(2) { error { @provider.refresh_access_token("r") }.kind }
  end

  test "creates with the request id and returns the stored object" do
    request = stub_request(:post, "#{API}/transfer")
      .with(query: { requestid: "abc", minorversion: 75 }, headers: { "Authorization" => "Bearer token" }, body: { Amount: 120.0 })
      .to_return(status: 200, body: { Transfer: { Id: "170", SyncToken: "0", Amount: 120.0 }, time: "2015-02-06T11:06:12.017-08:00" }.to_json)

    assert_equal "170", @provider.create("token", "123", "Transfer", { Amount: 120.0 }, request_id: "abc")["Id"]
    assert_requested request
  end

  test "reads the whole chart, page by page" do
    pages = [ Array.new(1000) { |i| { Id: i.to_s } }, [ { Id: "1000" } ] ]
    [ 1, 1001 ].each_with_index do |start, index|
      stub_request(:get, "#{API}/query")
        .with(query: { query: "select * from Account where Active = true startposition #{start} maxresults 1000", minorversion: 75 })
        .to_return(status: 200, body: { QueryResponse: { Account: pages[index] } }.to_json)
    end

    assert_equal 1001, @provider.accounts("token", "123").size
  end

  test "an empty chart is not an error" do
    stub_request(:get, /query/).to_return(status: 200, body: { QueryResponse: {}, time: "x" }.to_json)

    assert_empty @provider.accounts("token", "123")
  end

  test "sorts failures by whether something may have been created" do
    fault = { Fault: { Error: [ { Message: "Duplicate Name Exists Error", Detail: "The name supplied already exists.", code: "6240" } ], type: "ValidationFault" } }.to_json
    {
      { status: 400, body: fault } => :rejected,
      { status: 401, body: "" } => :unauthorized,
      { status: 403, body: "" } => :unauthorized,
      { status: 429, body: "" } => :rate_limited,
      { status: 500, body: fault } => :unavailable,
      { status: 200, body: "<html>" } => :unavailable,
      { status: 200, body: "{}" } => :unavailable
    }.each do |response, kind|
      stub_request(:post, /account/).to_return(response)
      raised = error { @provider.create("token", "123", "Account", {}, request_id: "x") }
      assert_equal kind, raised.kind, response.inspect
      assert_equal "Duplicate Name Exists Error: The name supplied already exists.", raised.message if response[:body] == fault
    end

    stub_request(:post, /account/).to_timeout
    assert_equal :unavailable, error { @provider.create("token", "123", "Account", {}, request_id: "x") }.kind
  end

  test "production is a separate host" do
    stub_request(:get, "https://quickbooks.api.intuit.com/v3/company/123/preferences?minorversion=75").to_return(status: 200, body: { Preferences: { a: 1 } }.to_json)

    production = Provider::QuickbooksOnline.new(client_id: "id", client_secret: "secret", environment: "production")
    assert_equal({ "a" => 1 }, production.preferences("token", "123"))
  end

  private
    def error(&)
      assert_raises(Provider::QuickbooksOnline::Error, &)
    end
end
