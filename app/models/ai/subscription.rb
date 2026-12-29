# AI on a person's own plan instead of an API key. Each vendor's command-line tool runs in the
# `ai-cli` service, which keeps every person's sign-in apart. Sure stores only which providers a
# person connected and in what order (User::AiAccounts), never a token.
#
# It's on when the AI configuration has `subscription` endpoints (AI_CLI_URL).
module Ai::Subscription
  PROVIDERS = {
    "claude" => "Claude",
    "codex" => "ChatGPT",
    "grok" => "Grok",
    "antigravity" => "Antigravity"
  }.freeze
  # The model name that leaves the choice to the tool and the person's plan.
  DEFAULT_MODEL = "default".freeze

  module_function

  def enabled? = endpoint.present?

  # Any of the providers' endpoints: they share the service's URL and token.
  def endpoint = Ai::Config.current.endpoints.find(&:subscription?)

  def name(provider) = PROVIDERS.fetch(provider.to_s)

  def client = Ai::Subscription::Client.new(endpoint)

  # Whose plan a call runs on. What a person starts (a `:user` feature) runs on their own account
  # and never on anyone else's. What runs for the family (a `:family` feature, or a job with no
  # user) runs on an admin's: the acting admin's, else the longest-standing connected admin's.
  def account_for(feature, family:, user:)
    return user if user && Ai::Routes.fetch(feature)[:consent] == :user
    return user if user&.admin? && user.ai_account_providers.any?

    family && family_account(family)
  end

  def family_account(family)
    family.users.where(role: %w[admin super_admin], active: true, ai_enabled: true)
          .order(:created_at, :id).find { _1.ai_account_providers.any? }
  end

  # The subscription routes `account` can use, its preferred provider first, each carrying the
  # account as its endpoint's owner. Other routes stay as they are, after them.
  def routes_for(routes, account)
    subscription, others = routes.partition(&:subscription?)
    mine = account&.ai_account_providers.to_a.filter_map do |provider|
      route = subscription.find { _1.endpoint.name == provider }
      route&.with(model: route.model.with(endpoint: route.endpoint.with(owner: account.id)))
    end
    mine + others
  end
end
