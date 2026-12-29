# The app's side of the ai-cli service (ai-cli/server.mjs): who is signed in, the steps of a
# sign-in, and one question at a time. Failures are Ai::Error, like a transport's.
class Ai::Subscription::Client
  # A sign-in in progress: `url` to open, then either `user_code` to type there, or (needs_code)
  # a code the page shows, to paste back here.
  Login = Data.define(:state, :url, :user_code, :needs_code, :error) do
    def self.from(body)
      body && new(state: body["state"], url: body["url"], user_code: body["user_code"],
                  needs_code: body["needs_code"] == true, error: body["error"])
    end

    def waiting? = state == "waiting"
    def signed_in? = state == "signed_in"
    def failed? = state == "failed"
  end

  Status = Data.define(:signed_in, :login)

  ERRORS = {
    "bad_request" => Ai::Error::Refused,
    "forbidden" => Ai::Error::Refused,
    "not_found" => Ai::Error::Refused,
    "not_signed_in" => Ai::Error::Unauthorized,
    "invalid_output" => Ai::Error::InvalidOutput,
    "rate_limited" => Ai::Error::RateLimited,
    "cli_failed" => Ai::Error::Upstream,
    "timeout" => Ai::Error::Timeout
  }.freeze
  # A sign-in waits for the tool to print its link, up to 30 seconds.
  CONTROL_TIMEOUT = 45

  def initialize(endpoint)
    @endpoint = endpoint
  end

  def healthy? = request(:get, "health").fetch("ok", false)

  # { "claude" => Status, ... }
  def status(owner)
    request(:get, "v1/owners/#{owner}").fetch("providers").transform_values do |provider|
      Status.new(signed_in: provider["signed_in"] == true, login: Login.from(provider["login"]))
    end
  end

  def start_login(owner, provider) = Login.from(request(:post, path(owner, provider, "login")))

  def submit_code(owner, provider, code) = Login.from(request(:post, path(owner, provider, "code"), { code: }))

  def cancel_login(owner, provider) = request(:delete, path(owner, provider, "login"))

  def sign_out(owner, provider) = request(:delete, path(owner, provider))

  # { "text" =>, "json" =>, "usage" => { "input_tokens" =>, "output_tokens" => } }
  def generate(owner, provider, prompt:, system:, schema:, model:, timeout:)
    body = { prompt:, system:, schema:, model: (model unless model == Ai::Subscription::DEFAULT_MODEL), timeout: timeout.ceil }.compact
    # The service stops the tool at `timeout`; wait a little longer for its answer.
    request(:post, path(owner, provider, "generate"), body, timeout: timeout + 15)
  end

  private
    attr_reader :endpoint

    def path(owner, provider, action = nil) = [ "v1/owners", owner, provider, action ].compact.join("/")

    def request(method, path, body = nil, timeout: CONTROL_TIMEOUT)
      connection = Ai::Transport::Http.internal_faraday(endpoint.base_url, timeout:)
      response = connection.run_request(method, path, body&.to_json,
                                        "Authorization" => "Bearer #{endpoint.api_key}", "Content-Type" => "application/json")
      parsed = parse(response.body)
      return parsed if response.success?

      type = parsed.dig("error", "type")
      message = parsed.dig("error", "message").presence || "the AI sign-in service answered #{response.status}"
      raise ERRORS.fetch(type, Ai::Error::Upstream).new(message, status: response.status)
    rescue Faraday::Error => error
      raise Ai::Error.from_exception(error) || Ai::Error::Unreachable.new(error.message)
    end

    def parse(body)
      parsed = JSON.parse(body.to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end
end
