# The web service the QuickBooks Web Connector calls. It signs in, then keeps
# asking for a request and handing back QuickBooks' answer until it is told that
# everything is done.
class QuickbooksItem::Desktop::WebService
  Operation = Data.define(:parameters, :result)

  # The operations of Intuit's service description, with their arguments in order.
  OPERATIONS = {
    "serverVersion" => Operation.new([], "string"),
    "clientVersion" => Operation.new(%w[strVersion], "string"),
    "authenticate" => Operation.new(%w[strUserName strPassword], "strings"),
    "connectionError" => Operation.new(%w[ticket hresult message], "string"),
    "sendRequestXML" => Operation.new(%w[ticket strHCPResponse strCompanyFileName qbXMLCountry qbXMLMajorVers qbXMLMinorVers], "string"),
    "receiveResponseXML" => Operation.new(%w[ticket response hresult message], "int"),
    "getLastError" => Operation.new(%w[ticket], "string"),
    "closeConnection" => Operation.new(%w[ticket], "string")
  }.freeze

  # Answers to authenticate besides a session.
  NOTHING_TO_DO = "none".freeze
  NOT_VALID = "nvu".freeze
  BUSY = "busy".freeze
  # Use whichever company file is open. Naming the known one would strand the
  # connection once the member moves it; the file is checked in either case.
  OPEN_COMPANY = "".freeze

  VERSION = "1.0".freeze

  def call(operation, arguments)
    case operation
    when "serverVersion" then VERSION
    when "clientVersion" then "" # Every version is accepted.
    when "authenticate" then authenticate(arguments["strUserName"], arguments["strPassword"])
    when "sendRequestXML" then send_request(arguments)
    when "receiveResponseXML" then receive_response(arguments)
    when "getLastError" then last_error(arguments["ticket"])
    when "connectionError" then connection_error(arguments)
    when "closeConnection" then close(arguments["ticket"])
    end
  end

  private
    def authenticate(username, password)
      item = QuickbooksItem.authenticate_web_connector(username, password)
      return [ SecureRandom.uuid, NOT_VALID ] unless item

      in_zone_of(item) do
        item.update!(web_connector_seen_at: Time.current)
        # A new run means the last one is over, closed or not.
        item.web_connector_session&.finish!
        conversation = QuickbooksItem::Desktop::Conversation
        conversation.prepare(item)
        next [ SecureRandom.uuid, NOTHING_TO_DO ] unless conversation.needed?(item)

        start_session(item, password, postings_total: conversation.waiting_count(item))
      end
    rescue ActiveRecord::RecordNotUnique
      [ SecureRandom.uuid, BUSY ]
    end

    # The password may have been replaced since it was checked.
    def start_session(item, password, postings_total:)
      item.with_lock do
        next [ SecureRandom.uuid, NOT_VALID ] unless item.connected? && item.web_connector_password?(password)

        [ QuickbooksWebConnectorSession.start!(item, postings_total: postings_total), OPEN_COMPANY ]
      end
    end

    # An empty request makes the Web Connector ask for the last error.
    def send_request(arguments)
      converse(arguments["ticket"]) do |conversation|
        conversation.next_request(
          host_answer: arguments["strHCPResponse"], company_file: arguments["strCompanyFileName"],
          qbxml_version: arguments["qbXMLMajorVers"].to_i
        )
      end || ""
    end

    def receive_response(arguments)
      converse(arguments["ticket"]) do |conversation|
        conversation.receive(arguments["response"], hresult: arguments["hresult"], message: arguments["message"])
      end || QuickbooksItem::Desktop::Conversation::FAILED
    end

    def last_error(ticket)
      QuickbooksWebConnectorSession.find_by_ticket(ticket)&.last_error || I18n.t("quickbooks_desktop.problems.session_over")
    end

    def connection_error(arguments)
      if (session = QuickbooksWebConnectorSession.find_by_ticket(arguments["ticket"]))
        details = [ arguments["message"], arguments["hresult"] ].compact_blank.join(" ")
        session.quickbooks_item.log_web_connector_problem(I18n.t("quickbooks_desktop.problems.not_opened", details: details))
        session.finish!
      end
      "done"
    end

    def close(ticket)
      QuickbooksWebConnectorSession.find_by_ticket(ticket)&.finish!
      "OK"
    end

    # Calls of one session take turns, and each commits before it is answered, so
    # a request is on record before QuickBooks sees it.
    #
    # @return [nil] when the session is over
    def converse(ticket)
      session = QuickbooksWebConnectorSession.find_by_ticket(ticket)
      return unless session

      in_zone_of(session.quickbooks_item) do
        session.with_lock do
          session.update!(expires_at: QuickbooksWebConnectorSession::LIFETIME.from_now)
          yield QuickbooksItem::Desktop::Conversation.new(session)
        end
      end
    rescue ActiveRecord::RecordNotFound
      nil
    end

    # Which transactions are ready depends on today's date where the family lives.
    def in_zone_of(item, &block)
      Time.use_zone(item.family.resolved_time_zone, &block)
    end
end
