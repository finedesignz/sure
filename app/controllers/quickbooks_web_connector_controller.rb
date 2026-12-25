# Where the QuickBooks Web Connector, a program next to QuickBooks Desktop, calls
# Sure. It signs in with the login of one connection, not as a member.
#
# Bodies carry passwords and bookkeeping, so nothing here logs them.
class QuickbooksWebConnectorController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_authentication

  MAX_BODY_SIZE = 5.megabytes

  def show
    render formats: :xml, content_type: "text/xml"
  end

  def create
    body = request.body.read(MAX_BODY_SIZE + 1).to_s
    return render_fault("Client", "Request too large", status: :content_too_large) if body.bytesize > MAX_BODY_SIZE

    call = QuickbooksItem::Desktop::Soap.parse(body, action: request.headers["SOAPAction"])
    result = QuickbooksItem::Desktop::WebService.new.call(call.operation, call.arguments)
    render body: QuickbooksItem::Desktop::Soap.response(call.operation, result), content_type: "text/xml"
  rescue QuickbooksItem::Desktop::Soap::Malformed => error
    render_fault("Client", error.message)
  rescue => error
    Rails.error.report(error, handled: true, context: { operation: call&.operation })
    render_fault("Server", "Something went wrong")
  end

  private
    # SOAP 1.1 sends faults with status 500.
    def render_fault(code, message, status: :internal_server_error)
      render body: QuickbooksItem::Desktop::Soap.fault(code, message), content_type: "text/xml", status: status
    end
end
