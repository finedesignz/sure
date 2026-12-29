require "test_helper"

class Ai::Transport::SubscriptionTest < ActiveSupport::TestCase
  include SubscriptionTestHelper
  include ActionMailer::TestHelper

  ai_capsule!

  SCHEMA = { type: "object", properties: { ok: { type: "boolean" } }, required: [ "ok" ], additionalProperties: false }.freeze

  setup do
    @family = families(:dylan_family)
    @admin = users(:family_admin)
    @member = users(:family_member)
    [ @admin, @member ].each { _1.update!(ai_enabled: true, preferences: {}) }
    @member.connect_ai_account!("claude")
  end

  def generate
    route = Ai.plan(:chat, family: @family, user: @member).route
    request = Ai::Transport::Base::Request.new(feature: :chat, family: @family, model: route.model, instructions: "Answer.",
                                               input: "Hello", schema: SCHEMA, schema_name: "answer")
    route.transport.generate(request)
  end

  test "sends the question to the owner's tool and records the usage with no cost" do
    stub = stub_request(:post, bridge_url("#{@member.id}/claude/generate"))
      .with(headers: { "Authorization" => "Bearer #{TOKEN}" }) do |request|
        body = JSON.parse(request.body)
        body["prompt"] == "Hello" && body["system"] == "Answer." && body["schema"].present? && !body.key?("model")
      end
      .to_return(bridge_answer({ ok: true }))

    with_subscriptions do
      response = assert_difference -> { @family.llm_usages.count }, 1 do
        generate
      end

      assert_equal({ "ok" => true }, response.json)
    end

    assert_requested stub
    usage = @family.llm_usages.order(:created_at).last
    assert_equal [ "claude", "chat", 12, 3 ], [ usage.provider, usage.operation, usage.prompt_tokens, usage.completion_tokens ]
    assert_nil usage.estimated_cost
    assert usage.succeeded?
  end

  {
    [ 429, "rate_limited" ] => Ai::Error::RateLimited,
    [ 502, "cli_failed" ] => Ai::Error::Upstream,
    [ 504, "timeout" ] => Ai::Error::Timeout,
    [ 422, "invalid_output" ] => Ai::Error::InvalidOutput,
    [ 403, "forbidden" ] => Ai::Error::Refused
  }.each do |(status, type), error|
    test "a #{type} answer is #{error.name.demodulize}" do
      stub_request(:post, bridge_url("#{@member.id}/claude/generate")).to_return(bridge_error(status, type))

      with_subscriptions { assert_raises(error) { generate } }
      assert_equal [ "claude" ], @member.reload.ai_account_providers
    end
  end

  test "a lapsed sign-in is marked, and the person and admins are told once" do
    stub_request(:post, bridge_url("#{@member.id}/claude/generate")).to_return(bridge_error(401, "not_signed_in"))
    admins = @family.users.where(role: %w[admin super_admin], active: true).count

    with_subscriptions do
      assert_enqueued_emails admins + 1 do
        assert_raises(Ai::Error::Unauthorized) { generate }
      end
    end

    assert_empty @member.reload.ai_account_providers
    assert @member.ai_account_states.dig("claude", "needs_sign_in")
  end
end
