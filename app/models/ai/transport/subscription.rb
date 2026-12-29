# One question to a vendor's command-line tool through the ai-cli service, on the plan of the
# endpoint's owner. The tool runs with its own tools off and sends no tool calls back; chat asks
# for them in the answer's JSON (Provider::Subscription).
class Ai::Transport::Subscription < Ai::Transport::Base
  private
    def run_generate(request)
      body = attempt do
        client.generate(endpoint.owner, endpoint.name,
                        prompt: request.input.to_s, system: request.instructions.to_s, schema: request.schema,
                        model: request.model.name, timeout: within_budget(endpoint.timeout_seconds))
      end
      json = body["json"]
      raise Ai::Error::InvalidOutput, "the answer wasn't JSON" unless json.is_a?(Hash) || json.is_a?(Array)

      usage = Ai::Tokens.new(input_tokens: body.dig("usage", "input_tokens"), output_tokens: body.dig("usage", "output_tokens"))
      Response.new(json:, usage:, finish_reason: :stop, json_mode: :strict)
    end

    # A plan has no model list to check: the service answering is all a probe asks.
    def run_probe(model, check, timeout:)
      raise NotImplementedError, "a subscription endpoint has no #{check} probe" unless check == :models
      raise Ai::Error::Upstream, "the AI sign-in service isn't healthy" unless client.healthy?

      model.name
    end

    def client = Ai::Subscription::Client.new(endpoint)
end
