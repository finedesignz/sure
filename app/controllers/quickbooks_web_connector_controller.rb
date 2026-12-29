# Where the QuickBooks Web Connector, a program next to QuickBooks Desktop, calls
# Sure. It signs in with the login of one connection, not as a member.
#
# Bodies carry passwords and bookkeeping, so nothing here logs them.
class QuickbooksWebConnectorController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_authentication

  # QuickBooks' answers can be long, but only a run under way gets any.
  MAX_BODY_SIZE = 5.megabytes
  MAX_BODY_SIZE_WITHOUT_TICKET = 64.kilobytes

  def show
    render formats: :xml, content_type: "text/xml"
  end

  def create
    body = read_body
    return too_large unless body

    call = QuickbooksItem::Desktop::Soap.parse(body, action: request.headers["SOAPAction"])
    result = QuickbooksItem::Desktop::WebService.new.call(call.operation, call.arguments)
    render body: QuickbooksItem::Desktop::Soap.response(call.operation, result), content_type: "text/xml"
  rescue QuickbooksItem::Desktop::Soap::Malformed => error
    render_fault("Client", error.message)
  rescue => error
    Rails.error.report(error, handled: true, context: { operation: call&.operation })
    capture("QuickBooks Web Connector request failed", operation: call&.operation, error: error.class.name)
    render_fault("Server", "Something went wrong")
  end

  private
    def too_large
      # An answer this long stops a run from ever finishing.
      # Only for a run under way, so that strangers can't fill the log.
      capture("QuickBooks Web Connector request was too large", bytes: request.content_length) if @run_under_way
      render_fault("Client", "Request too large", status: :content_too_large)
    end

    def capture(message, **metadata)
      DebugLogEntry.capture(category: "provider_sync_error", level: "error", source: self.class.name,
                            provider_key: "quickbooks", message: message, metadata: metadata)
    end

    # @return [String, nil] nil when it is too large
    def read_body
      body = request.body.read(MAX_BODY_SIZE_WITHOUT_TICKET + 1).to_s
      return body if body.bytesize <= MAX_BODY_SIZE_WITHOUT_TICKET
      @run_under_way = QuickbooksWebConnectorSession.find_by_ticket(QuickbooksItem::Desktop::Soap.ticket_in(body)).present?
      return unless @run_under_way

      body << request.body.read(MAX_BODY_SIZE + 1 - body.bytesize).to_s
      body if body.bytesize <= MAX_BODY_SIZE
    end

    # SOAP 1.1 sends faults with status 500.
    def render_fault(code, message, status: :internal_server_error)
      render body: QuickbooksItem::Desktop::Soap.fault(code, message), content_type: "text/xml", status: status
    end
end
