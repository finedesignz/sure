require "test_helper"

class Provider::SubscriptionTest < ActiveSupport::TestCase
  include SubscriptionTestHelper

  ai_capsule!

  TOOL = { name: "get_accounts", description: "Lists accounts",
           params_schema: { type: "object", properties: {}, required: [], additionalProperties: false }, strict: true }.freeze

  setup do
    @user = users(:family_member)
    @user.update!(ai_enabled: true, preferences: {})
    @user.connect_ai_account!("claude")
    @user.connect_ai_account!("codex")
    @chunks = []
  end

  def ask(**options)
    Provider::Subscription.new(@user).chat_response(
      "What do I have?", model: Ai::Subscription::DEFAULT_MODEL, instructions: "Be brief.", functions: [ TOOL ],
      streamer: ->(chunk) { @chunks << chunk }, family: @user.family, **options
    )
  end

  test "a tool call in the answer comes back as a function request" do
    stub = stub_request(:post, bridge_url("#{@user.id}/claude/generate"))
      .with { |request| JSON.parse(request.body).dig("schema", "properties", "tool_calls", "items", "properties", "name", "enum") == [ "get_accounts" ] }
      .to_return(bridge_answer({ reply: "", tool_calls: [ { name: "get_accounts", arguments: "{}" } ] }))

    with_subscriptions do
      response = ask

      assert response.success?, response.error&.message
      assert_equal [ "get_accounts" ], response.data.function_requests.map(&:function_name)
      assert_empty response.data.messages
      assert_empty @chunks
    end
    assert_requested stub
  end

  test "a reply is streamed, and tool results are sent with the next question" do
    stub = stub_request(:post, bridge_url("#{@user.id}/claude/generate"))
      .with { |request| JSON.parse(request.body)["prompt"].include?("Checking") }
      .to_return(bridge_answer({ reply: "You have Checking.", tool_calls: [] }))

    with_subscriptions do
      response = ask(function_results: [ { call_id: "c1", name: "get_accounts", arguments: "{}", output: [ "Checking" ], round: 1 } ])

      assert_equal "You have Checking.", response.data.messages.sole.output_text
      assert_equal [ "You have Checking." ], @chunks.map(&:data)
    end
    assert_requested stub
  end

  test "the final round offers no tools" do
    stub_request(:post, bridge_url("#{@user.id}/claude/generate"))
      .with { |request| !JSON.parse(request.body).dig("schema", "properties").key?("tool_calls") }
      .to_return(bridge_answer({ reply: "Done." }))

    with_subscriptions { assert_equal "Done.", ask(tool_choice: :none).data.messages.sole.output_text }
  end

  test "a provider out of quota hands the question to the next connected one" do
    first = stub_request(:post, bridge_url("#{@user.id}/claude/generate")).to_return(bridge_error(429, "rate_limited"))
    second = stub_request(:post, bridge_url("#{@user.id}/codex/generate")).to_return(bridge_answer({ reply: "Hi.", tool_calls: [] }))

    with_subscriptions { assert_equal "Hi.", ask.data.messages.sole.output_text }
    assert_requested first
    assert_requested second
  end

  test "with no connected account the response says how to connect one" do
    @user.update!(preferences: {})

    with_subscriptions do
      response = ask

      assert_not response.success?
      assert_match "Settings, AI accounts", response.error.message
    end
  end
end
