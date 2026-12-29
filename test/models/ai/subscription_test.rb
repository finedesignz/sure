require "test_helper"

class Ai::SubscriptionTest < ActiveSupport::TestCase
  include SubscriptionTestHelper

  setup do
    @family = families(:dylan_family)
    @admin = users(:family_admin)
    @member = users(:family_member)
    [ @admin, @member ].each { _1.update!(ai_enabled: true, preferences: {}) }
  end

  test "without AI_CLI_URL the configuration has no subscription endpoints" do
    with_env_overrides("AI_CLI_URL" => nil) do
      assert_not Ai::Subscription.enabled?
    end
  end

  test "with AI_CLI_URL, generation and chat run on subscriptions instead of API keys" do
    with_subscriptions("OPENAI_ACCESS_TOKEN" => "sk-test", "AI_CLI_CLAUDE_MODEL" => "opus") do
      config = Ai::Config.current
      %i[chat categorize detect_merchants enhance_merchants bill_setup extract_pdf].each do |feature|
        assert_equal %w[claude codex grok antigravity], config.routes_for(feature).map { _1.endpoint.name }, feature.to_s
      end
      assert_equal "opus", config.routes_for(:chat).first.model.name
      assert_equal Ai::Subscription::DEFAULT_MODEL, config.routes_for(:chat).second.model.name
      assert_equal :cloud, config.endpoint(:claude).location
    end
  end

  test "a person's own work runs on their own accounts, in their order, never anyone else's" do
    @admin.connect_ai_account!("claude")

    with_subscriptions do
      assert_equal :not_connected, Ai.availability(:chat, family: @family, user: @member).reason

      @member.connect_ai_account!("codex")
      @member.connect_ai_account!("grok")
      @member.prefer_ai_account!("grok")
      endpoints = Ai.plan(:chat, family: @family, user: @member).routes.map(&:endpoint)

      assert_equal %w[grok codex], endpoints.map(&:name)
      assert_equal [ @member.id.to_s ], endpoints.map(&:owner).uniq
    end
  end

  test "work that runs for the family uses a connected admin's account, never a member's" do
    @member.connect_ai_account!("codex")

    with_subscriptions do
      assert_equal :not_connected, Ai.availability(:categorize, family: @family).reason

      @admin.connect_ai_account!("claude")
      assert_equal @admin.id.to_s, Ai.plan(:categorize, family: @family).route.endpoint.owner
      assert_equal @admin.id.to_s, Ai.plan(:detect_merchants, family: @family, user: @member).route.endpoint.owner
    end
  end

  test "a lapsed sign-in is skipped until it is connected again" do
    @member.connect_ai_account!("claude")

    assert @member.mark_ai_account_needs_sign_in!("claude")
    assert_not @member.mark_ai_account_needs_sign_in!("claude"), "a second failure isn't news"
    assert_empty @member.ai_account_providers

    @member.connect_ai_account!("claude")
    assert_equal [ "claude" ], @member.ai_account_providers
  end

  test "two people's accounts are marked down apart" do
    with_subscriptions do
      endpoint = Ai::Config.current.endpoint(:claude)

      assert_not_equal Ai::DownMarks.key_key(endpoint.with(owner: @admin.id)), Ai::DownMarks.key_key(endpoint.with(owner: @member.id))
    end
  end
end
