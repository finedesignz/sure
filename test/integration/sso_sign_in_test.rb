require "test_helper"

# The other single sign-on tests use OmniAuth's mock mode, which skips the
# strategies. These run them, with the provider's answers stubbed.
class SsoSignInTest < ActionDispatch::IntegrationTest
  ISSUER = "https://test.example.com"

  setup do
    OmniAuth.config.test_mode = false
    @key = OpenSSL::PKey::RSA.new(2048)
    @identity = oidc_identities(:bob_google)
  end

  teardown { OmniAuth.config.test_mode = true }

  test "signs in through OpenID Connect" do
    request = start_openid_connect

    assert_difference -> { @identity.user.sessions.count }, 1 do
      finish_openid_connect(request)
    end
    assert_redirected_to root_path
  end

  test "refuses an ID token signed with another key" do
    request = start_openid_connect

    assert_no_difference -> { Session.count } do
      finish_openid_connect(request, signed_with: OpenSSL::PKey::RSA.new(2048))
    end
    assert_match %r{/auth/failure}, response.location
  end

  test "refuses an ID token issued for another sign-in" do
    request = start_openid_connect

    assert_no_difference -> { Session.count } do
      finish_openid_connect(request.merge("nonce" => "another"))
    end
    assert_match %r{/auth/failure}, response.location
  end

  test "refuses a callback whose state it did not issue" do
    request = start_openid_connect

    assert_no_difference -> { Session.count } do
      finish_openid_connect(request.merge("state" => "forged"))
    end
    assert_match %r{/auth/failure}, response.location
  end

  test "signs in through Google" do
    @identity.update!(provider: "google_oauth2")
    post "/auth/google_oauth2"
    request = Rack::Utils.parse_query(URI(response.location).query)
    id_token = JWT.encode({ iss: "https://accounts.google.com", sub: @identity.uid, aud: "test_client_id", iat: Time.now.to_i, exp: 5.minutes.from_now.to_i }, @key, "RS256")
    stub_json(:post, "https://oauth2.googleapis.com/token", access_token: "access", token_type: "Bearer", expires_in: 3600, id_token: id_token)
    stub_json(:post, "https://www.googleapis.com/oauth2/v3/tokeninfo", aud: "test_client_id", scope: "email profile")
    stub_json(:get, "https://www.googleapis.com/oauth2/v3/userinfo", sub: @identity.uid, email: @identity.user.email, email_verified: true)

    assert_difference -> { @identity.user.sessions.count }, 1 do
      get "/auth/google_oauth2/callback", params: { code: "code", state: request["state"] }
    end
    assert_redirected_to root_path
  end

  private
    def start_openid_connect
      stub_json(:get, "#{ISSUER}/.well-known/openid-configuration",
        issuer: ISSUER,
        authorization_endpoint: "#{ISSUER}/authorize",
        token_endpoint: "#{ISSUER}/token",
        userinfo_endpoint: "#{ISSUER}/userinfo",
        jwks_uri: "#{ISSUER}/jwks",
        response_types_supported: [ "code" ],
        subject_types_supported: [ "public" ],
        id_token_signing_alg_values_supported: [ "RS256" ])
      stub_json(:get, "#{ISSUER}/jwks", keys: [ JWT::JWK.new(@key, use: "sig", alg: "RS256").export ])

      post "/auth/openid_connect"
      assert_response :redirect
      assert response.location.start_with?("#{ISSUER}/authorize?"), response.location
      Rack::Utils.parse_query(URI(response.location).query)
    end

    def finish_openid_connect(request, signed_with: @key)
      claims = { iss: ISSUER, sub: @identity.uid, aud: "test_client_id", nonce: request["nonce"], iat: Time.now.to_i, exp: 5.minutes.from_now.to_i }
      id_token = JWT.encode(claims, signed_with, "RS256", kid: JWT::JWK.new(@key).kid)
      stub_json(:post, "#{ISSUER}/token", access_token: "access", token_type: "Bearer", id_token: id_token)
      stub_json(:get, "#{ISSUER}/userinfo", sub: @identity.uid, email: @identity.user.email)

      get "/auth/openid_connect/callback", params: { code: "code", state: request["state"] }
    end

    def stub_json(method, url, body)
      stub_request(method, url).to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end
end
