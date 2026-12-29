class AiAccountMailer < ApplicationMailer
  def needs_sign_in
    @user = params[:user]
    @account_owner = params[:account_owner]
    @provider_name = Ai::Subscription.name(params[:provider])
    @accounts_url = settings_ai_accounts_url

    mail(to: @user.email, subject: t(".subject", provider: @provider_name, product_name: product_name))
  end
end
