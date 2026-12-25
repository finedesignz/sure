# AI settings in the host's shell would change what the tests resolve. Setting reads some of them
# when the app loads, so this runs before boot. Live, recording and e2e runs need them; a test that
# wants one sets it with with_env_overrides.
require_relative "ai_legacy_setups"

AiLegacySetups::CONTROLLED.each { ENV.delete(_1) } unless %w[AI_LIVE RECORD_CASSETTES AI_E2E].any? { ENV[_1] == "1" }
