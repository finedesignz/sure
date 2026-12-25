# QuickBooks Online Accounting API client, for sending Sure's books to a company.
#
# Authentication is OAuth 2.0: an access token lasts an hour, and Intuit can
# rotate the refresh token on any refresh, so callers must store the new one and
# never refresh one connection twice at once (see QuickbooksConnection#fresh_access_token).
#
# Every create carries a `requestid`. QuickBooks answers a repeated request id
# with the first result instead of creating a second object, which makes a
# resend after a lost response safe.
#
# Docs: https://developer.intuit.com/app/developer/qbo/docs/api/accounting/all-entities/purchase
class Provider::QuickbooksOnline
  include HTTParty
  extend SslConfigurable

  headers "User-Agent" => "Sure Finance QuickBooks Client", "Accept" => "application/json"
  default_options.merge!({ timeout: 60 }.merge(httparty_ssl_options))

  AUTHORIZE_URL = "https://appcenter.intuit.com/connect/oauth2".freeze
  TOKEN_URL = "https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer".freeze
  REVOKE_URL = "https://developer.api.intuit.com/v2/oauth2/tokens/revoke".freeze
  SCOPE = "com.intuit.quickbooks.accounting".freeze
  BASE_URLS = {
    "sandbox" => "https://sandbox-quickbooks.api.intuit.com",
    "production" => "https://quickbooks.api.intuit.com"
  }.freeze
  MINOR_VERSION = 75
  # The most rows one query returns.
  PAGE_SIZE = 1000
  # Called under a row lock, so kept brief.
  TOKEN_TIMEOUT = 20
  # Intuit allows 10 requests a second and 500 a minute per company.
  MIN_REQUEST_INTERVAL = 0.13

  class Error < StandardError
    attr_reader :kind, :status, :code

    # kind: :unauthorized, :invalid_grant, :rate_limited, :rejected (QuickBooks
    # refused the request and created nothing) or :unavailable (no usable
    # answer, so a create may or may not have happened).
    def initialize(message, kind, status: nil, code: nil)
      super(message)
      @kind = kind
      @status = status
      @code = code
    end

    def rejected? = kind == :rejected
  end

  def self.configured?
    config.client_id.present? && config.client_secret.present?
  end

  def self.config
    Rails.configuration.x.quickbooks
  end

  def self.from_config(environment: config.environment)
    new(client_id: config.client_id, client_secret: config.client_secret, environment: environment) if configured?
  end

  def initialize(client_id:, client_secret:, environment:)
    @client_id = client_id
    @client_secret = client_secret
    @base_url = BASE_URLS.fetch(environment)
  end

  def authorization_url(redirect_uri:, state:)
    query = { client_id: client_id, response_type: "code", scope: SCOPE, redirect_uri: redirect_uri, state: state }
    "#{AUTHORIZE_URL}?#{URI.encode_www_form(query)}"
  end

  # @return [Hash] { access_token:, refresh_token:, expires_in: }
  def exchange_code(code:, redirect_uri:)
    token_request(grant_type: "authorization_code", code: code, redirect_uri: redirect_uri)
  end

  # @return [Hash] { access_token:, refresh_token:, expires_in: }
  def refresh_access_token(refresh_token)
    token_request(grant_type: "refresh_token", refresh_token: refresh_token)
  end

  def revoke(refresh_token)
    transport { self.class.post(REVOKE_URL, headers: token_headers.merge("Content-Type" => "application/json"), body: { token: refresh_token }.to_json, timeout: TOKEN_TIMEOUT) }
  end

  def company_info(access_token, realm_id)
    request(:get, access_token, realm_id, "companyinfo/#{ERB::Util.url_encode(realm_id)}").fetch("CompanyInfo", {})
  end

  def preferences(access_token, realm_id)
    request(:get, access_token, realm_id, "preferences").fetch("Preferences", {})
  end

  # Every active account in the company's chart.
  def accounts(access_token, realm_id)
    rows = []
    loop do
      statement = "select * from Account where Active = true startposition #{rows.size + 1} maxresults #{PAGE_SIZE}"
      page = request(:get, access_token, realm_id, "query", query: { query: statement }).dig("QueryResponse", "Account") || []
      rows.concat(page)
      return rows if page.size < PAGE_SIZE
    end
  end

  # A transaction of that day whose note carries the marker, if there is one.
  def find_transaction(access_token, realm_id, resource, date:, marker:)
    statement = "select * from #{resource} where TxnDate = '#{date.iso8601}' maxresults #{PAGE_SIZE}"
    rows = request(:get, access_token, realm_id, "query", query: { query: statement }).dig("QueryResponse", resource) || []
    rows.find { |row| row["PrivateNote"].to_s.end_with?(marker) }
  end

  # Creates one object (resource: "Account", "Purchase", "Deposit", ...) and
  # returns it as QuickBooks stored it.
  def create(access_token, realm_id, resource, body, request_id:)
    response = request(:post, access_token, realm_id, resource.downcase, query: { requestid: request_id }, body: body)
    created = response[resource]
    raise Error.new("QuickBooks returned no #{resource}", :unavailable) unless created.is_a?(Hash) && created["Id"].present?

    created
  end

  private
    attr_reader :client_id, :client_secret, :base_url

    def request(method, access_token, realm_id, path, query: {}, body: nil)
      pace
      options = { headers: { "Authorization" => "Bearer #{access_token}" }, query: query.merge(minorversion: MINOR_VERSION) }
      options[:headers]["Content-Type"] = "application/json" if body
      options[:body] = body.to_json if body
      response = transport { self.class.public_send(method, "#{base_url}/v3/company/#{ERB::Util.url_encode(realm_id)}/#{path}", options) }

      parse(response)
    end

    # Keeps a long run inside Intuit's limits, instead of meeting its 429.
    def pace
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      wait = @last_request_at ? MIN_REQUEST_INTERVAL - (now - @last_request_at) : 0
      sleep(wait) if wait.positive?
      @last_request_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def parse(response)
      json = parse_json(response)
      fault = json["Fault"] || json["fault"]
      return json if response.code.between?(200, 299) && fault.nil? && json.any?

      detail = Array(fault && (fault["Error"] || fault["error"])).first || {}
      code = detail["code"].presence
      message = [ detail["Message"] || detail["message"], detail["Detail"] || detail["detail"] ].compact_blank.uniq.join(": ").presence
      kind = case response.code
      # 403: the app lost its access, which refuses every request alike.
      when 401, 403 then :unauthorized
      when 429 then :rate_limited
      when 400, 404, 422 then :rejected
      when 200..299 then fault ? :rejected : :unavailable
      else :unavailable
      end

      raise Error.new(message || "QuickBooks answered with status #{response.code}", kind, status: response.code, code: code)
    end

    def token_request(**params)
      response = transport do
        self.class.post(TOKEN_URL, headers: token_headers.merge("Content-Type" => "application/x-www-form-urlencoded"), body: URI.encode_www_form(params), timeout: TOKEN_TIMEOUT)
      end
      json = parse_json(response)

      unless response.code == 200 && json["access_token"].present?
        kind = json["error"] == "invalid_grant" ? :invalid_grant : :unavailable
        raise Error.new("QuickBooks sign-in failed: #{json["error"].presence || "status #{response.code}"}", kind, status: response.code, code: json["error"])
      end

      { access_token: json["access_token"], refresh_token: json["refresh_token"].presence, expires_in: json["expires_in"].to_i }
    end

    def token_headers
      { "Authorization" => "Basic #{Base64.strict_encode64("#{client_id}:#{client_secret}")}" }
    end

    def transport
      yield
    rescue *Provider::HttpTransport::TRANSPORT_ERRORS => e
      raise Error.new("Could not reach QuickBooks: #{e.class.name}", :unavailable)
    end

    def parse_json(response)
      json = JSON.parse(response.body.to_s)
      json.is_a?(Hash) ? json : {}
    rescue JSON::ParserError
      {}
    end
end
