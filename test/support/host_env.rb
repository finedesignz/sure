# AI settings in the host's shell would change what the tests resolve. Setting reads some of them
# when it loads, so this runs before config/environment. Live, recording and e2e runs need them;
# a test that wants one sets it with with_env_overrides.
unless %w[AI_LIVE RECORD_CASSETTES AI_E2E].any? { ENV[_1] == "1" }
  ENV.delete_if { |name, _| name.match?(/\A(AI|ANTHROPIC|ASSISTANT|CATEGORIZATION|EMBEDDING|EXTERNAL_ASSISTANT|JEV|LLM|OPENAI|VECTOR_STORE)_/) }
end
