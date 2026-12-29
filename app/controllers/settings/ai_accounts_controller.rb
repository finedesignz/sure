# A person's own AI accounts (Ai::Subscription): sign in on the vendor's page, choose which one
# goes first, disconnect. The ai-cli service holds each sign-in; this keeps the person's list in
# step with it.
class Settings::AiAccountsController < ApplicationController
  layout "settings"

  before_action :require_subscriptions
  # A sign-in belongs to the person who made it, so support impersonation can't touch it.
  before_action :require_own_session, except: :show
  before_action :set_provider, except: :show

  rescue_from Ai::Error::Base, with: :service_failed

  def show
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("breadcrumbs.ai_accounts"), nil ] ]
    @statuses = begin
      synced_statuses
    rescue Ai::Error::Base => error
      Rails.logger.warn("[Settings::AiAccounts] #{error.class}: #{error.message}")
      flash.now[:alert] = t(".unreachable")
      {}
    end
  end

  def connect
    login = client.start_login(Current.user.id, @provider)
    redirect_to settings_ai_accounts_path, alert: (login_failed_message(login) if login&.failed?)
  end

  def code
    login = client.submit_code(Current.user.id, @provider, params[:code].to_s)
    redirect_to settings_ai_accounts_path, alert: (login_failed_message(login) if login&.failed?)
  end

  def prefer
    Current.user.prefer_ai_account!(@provider)
    redirect_to settings_ai_accounts_path
  end

  def destroy
    client.sign_out(Current.user.id, @provider)
    Current.user.disconnect_ai_account!(@provider)
    redirect_to settings_ai_accounts_path, notice: t(".success", provider: Ai::Subscription.name(@provider))
  end

  private
    def require_subscriptions
      redirect_to settings_preferences_path unless Ai::Subscription.enabled?
    end

    def require_own_session
      redirect_to settings_ai_accounts_path, alert: t("settings.ai_accounts.impersonating") unless own_session?
    end

    def own_session? = Current.true_user == Current.user

    def set_provider
      @provider = params[:provider].to_s
      head :not_found unless Ai::Subscription::PROVIDERS.key?(@provider)
    end

    def client = Ai::Subscription.client

    def synced_statuses
      statuses = client.status(Current.user.id)
      return statuses unless own_session?

      statuses.each do |provider, status|
        next unless Ai::Subscription::PROVIDERS.key?(provider)

        account = Current.user.ai_account_states[provider]
        if status.login&.signed_in?
          Current.user.connect_ai_account!(provider)
          # Forget the finished sign-in, so a later lapse isn't undone by it.
          client.cancel_login(Current.user.id, provider)
        elsif status.signed_in && account.nil?
          Current.user.connect_ai_account!(provider)
        elsif account && !status.signed_in
          Current.user.mark_ai_account_needs_sign_in!(provider)
        end
      end
    end

    def login_failed_message(login)
      t("settings.ai_accounts.failed", provider: Ai::Subscription.name(@provider), reason: login.error)
    end

    def service_failed(error)
      Rails.logger.warn("[Settings::AiAccounts] #{error.class}: #{error.message}")
      redirect_to settings_ai_accounts_path, alert: t("settings.ai_accounts.failed", provider: Ai::Subscription.name(@provider), reason: error.message)
    end
end
