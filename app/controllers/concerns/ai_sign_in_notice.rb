# Tells a person once per sign-in to Sure that an AI account needs signing in again: their own, or,
# for an admin, anyone's in the family, since background work may run on it.
module AiSignInNotice
  extend ActiveSupport::Concern

  included do
    before_action :notice_lapsed_ai_sign_in, if: -> { request.get? && request.format.html? && !turbo_frame_request? }
  end

  private
    def notice_lapsed_ai_sign_in
      return unless Current.user && Current.session
      return if session[:ai_sign_in_checked] == Current.session.id
      return unless Ai::Subscription.enabled?

      session[:ai_sign_in_checked] = Current.session.id
      people = Current.user.admin? ? Current.family.users.where(active: true).to_a : [ Current.user ]
      names = people.flat_map do |person|
        person.ai_account_states.select { |_, account| account["needs_sign_in"] }.keys.filter_map do |provider|
          next unless Ai::Subscription::PROVIDERS.key?(provider)

          person == Current.user ? Ai::Subscription.name(provider) : "#{Ai::Subscription.name(provider)} (#{person.display_name})"
        end
      end
      flash.now[:alert] ||= t("settings.ai_accounts.needs_sign_in", accounts: names.to_sentence) if names.any?
    end
end
