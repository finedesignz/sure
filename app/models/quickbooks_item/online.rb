# The QuickBooks Online side of a connection: the member's Intuit app, the
# tokens for one company, and API calls made with them.
module QuickbooksItem::Online
  extend ActiveSupport::Concern

  TOKEN_REFRESH_BUFFER = 5.minutes

  # The authorized company is not the one this connection belongs to.
  class CompanyMismatch < StandardError; end

  # Intuit didn't say what the company's home currency is.
  class CurrencyUnknown < StandardError; end

  included do
    with_options if: :online? do
      validates :client_id, presence: true
      validates :client_secret, presence: true, on: :create
      validates :environment, inclusion: { in: Provider::QuickbooksOnline::ENVIRONMENTS.keys }
    end
  end

  def online_provider
    Provider::QuickbooksOnline.new(client_id: client_id, client_secret: client_secret, environment: environment)
  end

  def realm_id
    company_key&.split(":", 2)&.last
  end

  # Finishes the sign-in Intuit sent the member back from.
  #
  # Reconnecting a company Sure already sent to returns that connection, with
  # this one's app and tokens, because its postings are the record of what the
  # company holds. If its member has left, this one adopts it.
  # @return [QuickbooksItem] the connection to carry on with
  def complete_online_authorization!(code:, realm_id:, redirect_uri:)
    key = "#{environment}:#{realm_id}"
    raise CompanyMismatch if company_key.present? && company_key != key

    tokens = online_provider.exchange_code(code: code, redirect_uri: redirect_uri)
    company = online_provider.company_info(tokens[:access_token], realm_id)
    currency = online_provider.preferences(tokens[:access_token], realm_id).dig("CurrencyPrefs", "HomeCurrency", "value").presence
    # Guessing it could enter amounts in the wrong currency.
    raise CurrencyUnknown if currency.nil?

    # Two sign-ins could otherwise each find the company free.
    family.with_lock do
      earlier = family.quickbooks_items.online.where.not(id: id).lock.find_by(company_key: key)
      raise CompanyMismatch if earlier&.sender && earlier.sender != user

      earlier.adopt!(user) if earlier && earlier.sender != user
      connection = earlier || self
      connection.update!(
        client_id: client_id, client_secret: client_secret, company_key: key,
        name: company["CompanyName"].presence || connection.name,
        home_currency: currency,
        connected_at: Time.current, status: :good, **token_attributes(tokens)
      )
      connection.log!("connected")
      destroy! if earlier
      connection
    end
  end

  # Calls the API with a valid token, refreshing it once if Intuit refuses it.
  def with_online_api
    token = fresh_access_token
    begin
      yield online_provider, token, realm_id
    rescue Provider::QuickbooksOnline::Error => error
      raise unless error.type == :unauthorized

      yield online_provider, fresh_access_token(rejected: token), realm_id
    end
  rescue Provider::QuickbooksOnline::Error => error
    requires_update! if error.reauthorize?
    raise
  end

  private
    # The row lock makes refreshes take turns: Intuit voids a refresh token that
    # is used twice. with_lock reloads, so a token refreshed meanwhile is used.
    def fresh_access_token(rejected: nil)
      with_lock do
        expiring = access_token.blank? || access_token_expires_at.nil? || access_token_expires_at <= TOKEN_REFRESH_BUFFER.from_now
        if expiring || access_token == rejected
          raise Provider::QuickbooksOnline::Error.new("QuickBooks is not connected", :invalid_grant) if refresh_token.blank?

          update!(token_attributes(online_provider.refresh(refresh_token)))
        end
        access_token
      end
    end

    def token_attributes(tokens)
      { access_token: tokens[:access_token],
        refresh_token: tokens[:refresh_token] || refresh_token,
        access_token_expires_at: tokens[:expires_in].seconds.from_now }
    end

    # Best effort: the member asked to disconnect, so Sure forgets the tokens
    # whether or not Intuit answers.
    def revoke_online_authorization
      token = refresh_token
      update!(access_token: nil, refresh_token: nil, access_token_expires_at: nil)
      online_provider.revoke(token) if token.present?
    rescue Provider::QuickbooksOnline::Error => error
      Rails.logger.warn("QuickBooks revoke failed for item #{id}: #{error.message}")
    end
end
