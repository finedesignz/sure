require "test_helper"

class Settings::AiAccountsControllerTest < ActionDispatch::IntegrationTest
  include SubscriptionTestHelper

  setup do
    @user = users(:family_member)
    @user.update!(preferences: {})
    sign_in @user
  end

  test "redirects when subscriptions are off" do
    with_env_overrides("AI_CLI_URL" => nil) do
      get settings_ai_accounts_url

      assert_redirected_to settings_preferences_url
    end
  end

  test "lists the four providers" do
    stub_request(:get, "#{BRIDGE}/v1/owners/#{@user.id}").to_return(bridge_status({}))

    with_subscriptions do
      get settings_ai_accounts_url

      assert_response :ok
      Ai::Subscription::PROVIDERS.each_key { assert_select "li#ai_account_#{_1}" }
    end
  end

  test "shows a waiting sign-in's link and code" do
    login = { state: "waiting", url: "https://auth.openai.com/codex/device", user_code: "ABCD-12345", needs_code: false, error: nil }
    stub_request(:get, "#{BRIDGE}/v1/owners/#{@user.id}").to_return(bridge_status(codex: { signed_in: false, login: }))

    with_subscriptions do
      get settings_ai_accounts_url

      assert_select "li#ai_account_codex a[href=?]", "https://auth.openai.com/codex/device"
      assert_select "li#ai_account_codex code", "ABCD-12345"
    end
  end

  test "records a finished sign-in" do
    login = { state: "signed_in", url: nil, user_code: nil, needs_code: true, error: nil }
    stub_request(:get, "#{BRIDGE}/v1/owners/#{@user.id}").to_return(bridge_status(claude: { signed_in: true, login: }))
    forget = stub_request(:delete, bridge_url("#{@user.id}/claude/login")).to_return(status: 200, body: "{}")

    with_subscriptions { get settings_ai_accounts_url }

    assert_equal [ "claude" ], @user.reload.ai_account_providers
    assert_requested forget
  end

  test "starts a sign-in, passes on a pasted code, and disconnects" do
    waiting = { state: "waiting", url: "https://claude.com/oauth", user_code: nil, needs_code: true, error: nil }
    start = stub_request(:post, bridge_url("#{@user.id}/claude/login")).to_return(status: 200, body: waiting.to_json)
    code = stub_request(:post, bridge_url("#{@user.id}/claude/code"))
      .with(body: { code: "abc123#xyz" }.to_json)
      .to_return(status: 200, body: waiting.merge(state: "signed_in").to_json)
    sign_out = stub_request(:delete, bridge_url("#{@user.id}/claude")).to_return(status: 200, body: { signed_in: false }.to_json)

    with_subscriptions do
      post connect_settings_ai_accounts_url(provider: "claude")
      post code_settings_ai_accounts_url(provider: "claude"), params: { code: "abc123#xyz" }
      @user.connect_ai_account!("claude")
      delete account_settings_ai_accounts_url(provider: "claude")

      assert_redirected_to settings_ai_accounts_url
    end

    assert_requested start
    assert_requested code
    assert_requested sign_out
    assert_empty @user.reload.ai_account_providers
  end

  test "an unknown provider is not found" do
    with_subscriptions do
      post connect_settings_ai_accounts_url(provider: "other")

      assert_response :not_found
    end
  end

  test "says so when the sign-in service is unreachable" do
    stub_request(:get, "#{BRIDGE}/v1/owners/#{@user.id}").to_raise(Errno::ECONNREFUSED)

    with_subscriptions do
      get settings_ai_accounts_url

      assert_response :ok
    end
  end
end
