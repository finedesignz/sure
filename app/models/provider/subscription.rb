# Chat on the person's own AI plan (Ai::Subscription), with the interface the assistant's
# responder uses. A vendor's command-line tool can't call Sure's tools, so the answer is a JSON
# object: either the reply, or the tool calls Sure should run before asking again. Each request
# carries the whole conversation, and failures move on to the person's next connected provider.
class Provider::Subscription < Provider
  include Provider::LlmConcept

  Error = Class.new(Provider::Error)

  # The newest turns kept when a conversation outgrows this many characters.
  TRANSCRIPT_LIMIT = 200_000

  def initialize(user)
    @user = user
  end

  def provider_name = "Your AI accounts"
  def supports_model?(_model) = true
  def supported_models_description = "your connected AI accounts"

  def chat_response(prompt, model:, instructions: nil, functions: [], function_results: [], tool_choice: nil,
                    messages: nil, conversation_history: [], streamer: nil, previous_response_id: nil,
                    session_id: nil, user_identifier: nil, family: nil)
    with_provider_response do
      tools = tool_choice == :none ? [] : functions
      answer = generate(
        family: family || user.family,
        instructions: system_prompt(instructions, tools),
        input: transcript(prompt, conversation_history, function_results),
        schema: answer_schema(tools)
      )
      response = chat_response_from(answer, model)

      response.messages.each do |message|
        streamer&.call(ChatStreamChunk.new(type: "output_text", data: message.output_text, usage: nil))
      end
      response
    end
  end

  private
    attr_reader :user

    def generate(family:, instructions:, input:, schema:)
      plan = Ai::Router.new(family:, user:).resolve(:chat)
      raise Error, plan.message_for(user) unless plan.is_a?(Ai::Plan)

      routes = plan.routes.select(&:subscription?)
      up = routes.reject { Ai::DownMarks.down?(_1) }
      failure = nil
      # Someone is waiting, so when every provider is marked down they're all tried anyway.
      (up.presence || routes).each do |route|
        request = Ai::Transport::Base::Request.new(feature: :chat, family:, model: route.model, instructions:, input:,
                                                   schema:, schema_name: "assistant_turn")
        return route.transport.generate(request).json
      rescue *Ai::DownMarks::FAILOVER, Ai::Error::InvalidOutput => error
        Ai::DownMarks.mark(route, error) unless error.is_a?(Ai::Error::InvalidOutput)
        failure = error
      end
      raise failure
    end

    def system_prompt(instructions, tools)
      return instructions.to_s if tools.empty?

      definitions = tools.map { { name: _1[:name], description: _1[:description], arguments_schema: _1[:params_schema] } }
      <<~PROMPT
        #{instructions}

        ## Calling tools

        You can't run anything yourself. To use a tool listed below, add it to "tool_calls" with its
        arguments as a JSON object encoded in a string, and leave "reply" empty. Sure runs the calls
        and asks you again with their results. When you can answer, put the answer in "reply" and
        leave "tool_calls" empty.

        Tools:
        #{definitions.to_json}
      PROMPT
    end

    def answer_schema(tools)
      properties = { reply: { type: "string" } }
      if tools.any?
        call = {
          type: "object",
          properties: { name: { type: "string", enum: tools.map { _1[:name] } }, arguments: { type: "string" } },
          required: %w[name arguments],
          additionalProperties: false
        }
        properties[:tool_calls] = { type: "array", items: call }
      end

      { type: "object", properties:, required: properties.keys.map(&:to_s), additionalProperties: false }
    end

    # The conversation as JSON, oldest first, ending with the message to answer and the tool calls
    # already made for it.
    def transcript(prompt, history, function_results)
      turns = history.filter_map { turn(_1) }
      current = [ { role: "user", text: prompt.to_s } ]
      if function_results.any?
        current << { role: "assistant", tool_calls: function_results.map { tool_record(_1) } }
      end

      size = current.to_json.length
      kept = turns.reverse.take_while { (size += _1.to_json.length) <= TRANSCRIPT_LIMIT }.reverse

      "The conversation so far, oldest first. Answer the last user message.\n#{(kept + current).to_json}"
    end

    def turn(message)
      calls = message.tool_calls.map { tool_record(_1.to_result) }
      return if message.content.blank? && calls.empty?

      { role: message.role, text: message.content.presence, tool_calls: calls.presence }.compact
    end

    def tool_record(result)
      { name: result[:name], arguments: ToolCall::Function.serialize_arguments(result[:arguments]), result: result[:output] }
    end

    def chat_response_from(answer, model)
      answer = {} unless answer.is_a?(Hash)
      calls = Array(answer["tool_calls"]).filter_map do |call|
        next unless call.is_a?(Hash) && call["name"].present?

        id = "call_#{SecureRandom.hex(12)}"
        ChatFunctionRequest.new(id:, call_id: id, function_name: call["name"],
                                function_args: ToolCall::Function.serialize_arguments(call["arguments"]))
      end
      id = SecureRandom.uuid
      # Text sent along with tool calls is a plan, not the answer.
      reply = answer["reply"].to_s if calls.empty?
      messages = reply.present? ? [ ChatMessage.new(id:, output_text: reply) ] : []

      ChatResponse.new(id:, model:, messages:, function_requests: calls)
    end
end
