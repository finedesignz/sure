# QuickBooks Online Accounting API client.
#
# Intuit's access tokens last an hour. It replaces the refresh token about once
# a day and voids the old one, so callers must store whatever comes back and
# never refresh the same connection twice at once (QuickbooksItem::Online).
#
# Docs: https://developer.intuit.com/app/developer/qbo/docs/develop
class Provider::QuickbooksOnline
  include HTTParty
  extend SslConfigurable

  ENVIRONMENTS = {
    "sandbox" => "https://sandbox-quickbooks.api.intuit.com",
    "production" => "https://quickbooks.api.intuit.com"
  }.freeze
  AUTHORIZE_URL = "https://appcenter.intuit.com/connect/oauth2".freeze
  TOKEN_URL = "https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer".freeze
  REVOKE_URL = "https://developer.api.intuit.com/v2/oauth2/tokens/revoke".freeze
  SCOPE = "com.intuit.quickbooks.accounting".freeze
  MINOR_VERSION = 75
  PAGE_SIZE = 1000

  # Intuit gives up on a request after 45 seconds.
  headers "User-Agent" => "Sure Finance QuickBooks Client"
  default_options.merge!({ timeout: 60 }.merge(httparty_ssl_options))

  # The token endpoint is called under a row lock, so keep that brief.
  TOKEN_TIMEOUT = 20

  class Error < StandardError
    attr_reader :type, :status, :code, :retry_after

    def initialize(message, type, status: nil, code: nil, retry_after: nil)
      super(message)
      @type = type
      @status = status
      @code = code
      @retry_after = retry_after
    end

    # Intuit validated the request and refused it, so it stored nothing. Any
    # other failure, above all no answer, says nothing about what it stored.
    def refused?
      type == :validation
    end

    # Nothing works until a member connects again.
    def reauthorize?
      type.in?(%i[invalid_grant unauthorized forbidden])
    end
  end

  def initialize(client_id:, client_secret:, environment:)
    @client_id = client_id
    @client_secret = client_secret
    @base_url = ENVIRONMENTS.fetch(environment)
  end

  def authorization_url(redirect_uri:, state:)
    query = { client_id: client_id, response_type: "code", scope: SCOPE, redirect_uri: redirect_uri, state: state }
    "#{AUTHORIZE_URL}?#{URI.encode_www_form(query)}"
  end

  # @return [Hash] { access_token:, refresh_token:, expires_in: }
  def exchange_code(code:, redirect_uri:)
    token_request(grant_type: "authorization_code", code: code, redirect_uri: redirect_uri)
  end

  def refresh(refresh_token)
    token_request(grant_type: "refresh_token", refresh_token: refresh_token)
  end

  def revoke(token)
    response = perform("revoke") do
      self.class.post(REVOKE_URL, headers: json_headers, body: { token: token }.to_json, basic_auth: basic_auth, timeout: TOKEN_TIMEOUT)
    end
    raise error_for(response, "revoke") unless response.code == 200
  end

  def company_info(access_token, realm_id)
    get(access_token, realm_id, "companyinfo/#{escape(realm_id)}").fetch("CompanyInfo", {})
  end

  def preferences(access_token, realm_id)
    get(access_token, realm_id, "preferences").fetch("Preferences", {})
  end

  # Every record the condition matches, page by page.
  def query_all(access_token, realm_id, entity, where:)
    records = []
    loop do
      statement = "select * from #{entity} where #{where} startposition #{records.size + 1} maxresults #{PAGE_SIZE}"
      page = get(access_token, realm_id, "query", query: statement).dig("QueryResponse", entity) || []
      records.concat(page)
      return records if page.size < PAGE_SIZE
    end
  end

  # Creates one record. Intuit answers a repeated `request_id` with its first
  # response instead of creating a second record.
  # @param body [String] JSON
  # @return [Hash] the created record
  def create(access_token, realm_id, entity, body, request_id: nil)
    operation = "create #{entity}"
    response = perform(operation) do
      self.class.post(url(realm_id, entity.downcase, { requestid: request_id }.compact), headers: json_headers(access_token), body: body)
    end
    record = parse(response, operation)[entity]
    raise Error.new("QuickBooks #{operation} returned no record", :no_answer, status: response.code) unless record.is_a?(Hash) && record["Id"].present?

    record
  end

  # A quoted literal for a query condition.
  def self.quote(value)
    "'#{value.to_s.gsub(/[\\']/) { |character| "\\#{character}" }}'"
  end

  private
    attr_reader :client_id, :client_secret, :base_url

    def get(access_token, realm_id, path, params = {})
      operation = "read #{path.split("/").first}"
      parse(perform(operation) { self.class.get(url(realm_id, path, params), headers: json_headers(access_token)) }, operation)
    end

    def url(realm_id, path, params)
      "#{base_url}/v3/company/#{escape(realm_id)}/#{path}?#{URI.encode_www_form(params.merge(minorversion: MINOR_VERSION))}"
    end

    def escape(value)
      ERB::Util.url_encode(value.to_s)
    end

    def json_headers(access_token = nil)
      { "Accept" => "application/json", "Content-Type" => "application/json",
        "Authorization" => ("Bearer #{access_token}" if access_token) }.compact
    end

    def basic_auth
      { username: client_id, password: client_secret }
    end

    def token_request(**params)
      response = perform("token") do
        self.class.post(TOKEN_URL, headers: { "Accept" => "application/json" }, body: params, basic_auth: basic_auth, timeout: TOKEN_TIMEOUT)
      end
      body = json(response)
      unless response.code == 200 && body["access_token"].present?
        code = body["error"].presence
        type = code == "invalid_grant" ? :invalid_grant : :token
        raise Error.new("QuickBooks refused the sign-in (#{code || response.code})", type, status: response.code, code: code)
      end

      { access_token: body["access_token"], refresh_token: body["refresh_token"].presence, expires_in: body["expires_in"].to_i }
    end

    def perform(operation)
      yield
    rescue *Provider::HttpTransport::TRANSPORT_ERRORS => error
      raise Error.new("QuickBooks did not answer (#{operation}: #{error.class.name})", :no_answer)
    end

    # A 200 can still carry a Fault, so the body decides.
    def parse(response, operation)
      body = json(response)
      raise error_for(response, operation, body) if response.code != 200 || body.key?("Fault") || body.empty?

      body
    end

    def error_for(response, operation, body = json(response))
      fault = body["Fault"].is_a?(Hash) ? body["Fault"] : {}
      first = Array(fault["Error"]).first || {}
      detail = first["Detail"].presence || first["Message"].presence || "HTTP #{response.code}"
      log_failure(response, operation, first["code"])

      Error.new(detail, error_type(response.code, fault["type"]), status: response.code, code: first["code"].presence,
                retry_after: response.headers["retry-after"].presence&.to_i)
    end

    def error_type(status, fault_type)
      case status
      when 401 then :unauthorized
      when 403 then :forbidden
      when 429 then :rate_limited
      when 200, 400 then fault_type.to_s.casecmp?("ValidationFault") ? :validation : :no_answer
      else :no_answer
      end
    end

    # intuit_tid is what Intuit's support asks for.
    def log_failure(response, operation, code)
      Rails.logger.warn("QuickBooks #{operation} failed: status=#{response.code} code=#{code} intuit_tid=#{response.headers["intuit_tid"]}")
    end

    def json(response)
      parsed = JSON.parse(response.body.to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end
end
