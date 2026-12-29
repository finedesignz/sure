# A setup with AI on each person's own plan: the ai-cli service configured, and its answers stubbed.
module SubscriptionTestHelper
  BRIDGE = "http://ai-cli.test:8787".freeze
  TOKEN = "bridge-token-0123456789".freeze

  def with_subscriptions(env = {}, &block)
    with_env_overrides({ "AI_CLI_URL" => BRIDGE, "AI_CLI_TOKEN" => TOKEN }.merge(env), &block)
  end

  def bridge_url(path) = "#{BRIDGE}/v1/owners/#{path}"

  def bridge_answer(json, input_tokens: 12, output_tokens: 3)
    { status: 200, headers: { "Content-Type" => "application/json" },
      body: { text: json.to_json, json:, usage: { input_tokens:, output_tokens: } }.to_json }
  end

  def bridge_error(status, type, message = type)
    { status:, headers: { "Content-Type" => "application/json" }, body: { error: { type:, message: } }.to_json }
  end

  def bridge_status(providers)
    body = Ai::Subscription::PROVIDERS.keys.index_with { { signed_in: false, login: nil } }.merge(providers.stringify_keys)
    { status: 200, headers: { "Content-Type" => "application/json" }, body: { providers: body }.to_json }
  end
end
