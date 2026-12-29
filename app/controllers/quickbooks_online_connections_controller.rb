# Connects a QuickBooks Online company through Intuit's sign-in.
class QuickbooksOnlineConnectionsController < ApplicationController
  include SafeProviderRedirect

  TRUSTED_HOSTS = %w[intuit.com].freeze
  STATES_SESSION_KEY = :quickbooks_oauth_states
  MAX_PENDING_STATES = 5

  before_action :require_admin!
  before_action :require_preview_features!

  def create
    item = Current.family.quickbooks_items.online.build(user: Current.user, name: t("quickbooks_items.editions.online"), **connection_params)

    own_items.where(company_key: nil, created_at: ...1.day.ago).destroy_all
    if item.save
      redirect_to_intuit(item)
    else
      redirect_to quickbooks_items_path, alert: item.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def reauthorize
    redirect_to_intuit(own_items.find(params[:id]))
  end

  def callback
    item = consume_state(params[:state])
    return finish(alert: t(".invalid_callback")) if item.nil?
    return finish(alert: t(".authorization_error")) if params[:error].present?
    return finish(alert: t(".invalid_callback")) if params[:code].blank? || params[:realmId].blank?

    connection = item.complete_online_authorization!(code: params[:code], realm_id: params[:realmId], redirect_uri: callback_url)
    # Fills in where things go. Nothing is sent before sending is switched on.
    connection.sync_later
    redirect_to quickbooks_item_path(connection), notice: t(connection.sending_enabled? ? ".reconnected" : ".success"), status: :see_other
  rescue QuickbooksItem::Online::CompanyMismatch
    finish(alert: t(".company_mismatch"))
  rescue QuickbooksItem::Online::CurrencyUnknown
    finish(alert: t(".currency_unknown"))
  rescue Provider::QuickbooksOnline::Error => error
    # Intuit's own message is English, so it goes to the support log.
    DebugLogEntry.capture(
      category: "provider_sync_error", level: "error", source: self.class.name, provider_key: "quickbooks",
      family: Current.family, message: "Connecting to QuickBooks Online failed: #{error.message}",
      metadata: { quickbooks_item_id: item.id, type: error.type, code: error.code }
    )
    finish(alert: t(".failed"))
  end

  private
    def own_items
      Current.family.quickbooks_items.online.where(user: Current.user)
    end

    def connection_params
      params.require(:quickbooks_item).permit(:client_id, :client_secret, :environment).to_h.symbolize_keys
    end

    def finish(alert:)
      redirect_to quickbooks_items_path, alert: alert, status: :see_other
    end

    def callback_url
      callback_quickbooks_online_connections_url
    end

    def redirect_to_intuit(item)
      safe_redirect_to_provider(
        item.online_provider.authorization_url(redirect_uri: callback_url, state: issue_state_for(item)),
        trusted_hosts: TRUSTED_HOSTS, fallback_path: quickbooks_items_path,
        fallback_alert: t("quickbooks_online_connections.redirect_blocked"), status: :see_other
      )
    end

    # state => item id, so two tabs can each finish. Bounded, to keep the cookie small.
    def issue_state_for(item)
      state = SecureRandom.urlsafe_base64(32)
      session[STATES_SESSION_KEY] = pending_states.merge(state => item.id).to_a.last(MAX_PENDING_STATES).to_h
      state
    end

    def consume_state(state)
      pending = pending_states
      item_id = pending.delete(state.to_s)
      session[STATES_SESSION_KEY] = pending
      own_items.find_by(id: item_id) if item_id
    end

    def pending_states
      session[STATES_SESSION_KEY].to_h
    end
end
