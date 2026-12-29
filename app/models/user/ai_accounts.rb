# Which of their own AI plans a person connected (Ai::Subscription): preferences["ai_accounts"]
# keeps the providers, whether each sign-in still works, and the person's order. The sign-in itself
# lives in the ai-cli service.
module User::AiAccounts
  extend ActiveSupport::Concern

  # Connected providers that still work, the preferred one first.
  def ai_account_providers
    accounts = ai_account_states
    ai_account_order.select { accounts.key?(_1) && !accounts[_1]["needs_sign_in"] }
  end

  def ai_account_states = preferences&.dig("ai_accounts", "providers") || {}

  def ai_account_order
    Array(preferences&.dig("ai_accounts", "order")) & Ai::Subscription::PROVIDERS.keys | Ai::Subscription::PROVIDERS.keys
  end

  def connect_ai_account!(provider)
    update_ai_accounts { |accounts, _order| accounts[provider.to_s] = { "needs_sign_in" => false } }
  end

  def disconnect_ai_account!(provider)
    update_ai_accounts { |accounts, _order| accounts.delete(provider.to_s) }
  end

  def prefer_ai_account!(provider)
    update_ai_accounts { |_accounts, order| order.unshift(provider.to_s).uniq! }
  end

  # @return [Boolean] whether this call is the one that found the sign-in gone, so it's told once
  def mark_ai_account_needs_sign_in!(provider)
    changed = false
    update_ai_accounts do |accounts, _order|
      account = accounts[provider.to_s]
      next unless account && !account["needs_sign_in"]

      account["needs_sign_in"] = true
      changed = true
    end
    changed
  end

  private
    def update_ai_accounts
      with_locked_preferences do |preferences|
        stored = preferences["ai_accounts"] || {}
        accounts = stored["providers"] || {}
        order = Array(stored["order"])
        yield accounts, order
        preferences["ai_accounts"] = { "providers" => accounts, "order" => order }
      end
    end
end
