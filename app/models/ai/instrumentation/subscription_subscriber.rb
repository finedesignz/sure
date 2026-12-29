# What a call on a person's own plan (Ai::Subscription) leaves behind. RubyLLM doesn't make these
# calls, so UsageSubscriber sees none: this writes their llm_usages row, with no cost, since the
# plan is already paid for. A sign-in that has lapsed is marked on the person, who is told once.
class Ai::Instrumentation::SubscriptionSubscriber
  def call(event)
    payload = event.payload
    endpoint = payload[:endpoint] || {}
    return unless endpoint[:protocol] == :subscription

    record_usage(payload, endpoint)
    notice_lapsed_sign_in(endpoint) if payload[:error] == Ai::Error::Unauthorized.name
  rescue StandardError => error
    Rails.logger.error("[Ai::Instrumentation::SubscriptionSubscriber] #{error.class}: #{error.message}")
  end

  private
    def record_usage(payload, endpoint)
      family = Family.find_by(id: payload[:family_id]) if payload[:family_id]
      return unless family

      tokens = payload[:usage]
      family.llm_usages.create!(
        provider: endpoint[:name],
        model: payload.dig(:route, :model),
        operation: payload[:feature],
        status: payload[:error] ? "failed" : "succeeded",
        call_id: payload[:call_id],
        prompt_tokens: tokens&.prompt_tokens.to_i,
        completion_tokens: tokens&.output_tokens.to_i,
        total_tokens: tokens&.total_tokens.to_i,
        estimated_cost: nil,
        metadata: {
          route: payload[:route],
          correlation_id: payload[:correlation_id],
          subscription: true,
          error: payload[:error_message]
        }.compact
      )
    end

    def notice_lapsed_sign_in(endpoint)
      user = User.find_by(id: endpoint[:owner])
      return unless user&.mark_ai_account_needs_sign_in!(endpoint[:name])

      # The person, and the family's admins, whose background work may run on this sign-in.
      admins = user.family.users.where(role: %w[admin super_admin], active: true)
      [ user, *admins ].uniq.each do |recipient|
        AiAccountMailer.with(user: recipient, account_owner: user, provider: endpoint[:name]).needs_sign_in.deliver_later
      end
    end
end
