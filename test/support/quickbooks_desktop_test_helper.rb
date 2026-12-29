# Stands in for the QuickBooks Web Connector and the company file behind it. The
# answers have the shape Intuit documents; none were recorded from QuickBooks.
module QuickbooksDesktopTestHelper
  include QuickbooksTestHelper

  COMPANY_FILE = 'C:\Books\rock castle.qbw'.freeze

  def create_desktop_item(**attributes)
    create_quickbooks_item(edition: "desktop", company_key: nil, home_currency: nil, name: "QuickBooks Desktop", **attributes).tap do |item|
      @password = item.connect_web_connector!
    end
  end

  def service
    QuickbooksItem::Desktop::WebService.new
  end

  def authenticate(password: @password)
    service.call("authenticate", { "strUserName" => @item.web_connector_username, "strPassword" => password })
  end

  def sign_in_web_connector
    ticket, company = authenticate
    assert_equal "", company
    ticket
  end

  def next_request(ticket, host_answer: "", company_file: COMPANY_FILE, version: 16)
    service.call("sendRequestXML", { "ticket" => ticket, "strHCPResponse" => host_answer, "strCompanyFileName" => company_file,
                                     "qbXMLCountry" => "US", "qbXMLMajorVers" => version.to_s, "qbXMLMinorVers" => "0" })
  end

  def answer(ticket, response, hresult: "", message: "")
    service.call("receiveResponseXML", { "ticket" => ticket, "response" => response, "hresult" => hresult, "message" => message })
  end

  def last_error(ticket)
    service.call("getLastError", { "ticket" => ticket })
  end

  def close(ticket)
    service.call("closeConnection", { "ticket" => ticket })
  end

  def company_answer(name: "Rock Castle Construction", stamp: nil, closing_date: nil, home_currency: nil)
    xml = file_fixture("quickbooks/company.xml").read
    xml = xml.gsub("Rock Castle Construction", name)
    xml = xml.sub("{00000000-0000-0000-0000-000000000000}", stamp) if stamp
    xml = xml.sub("2020-12-31", closing_date.iso8601) if closing_date
    if home_currency
      xml = xml.sub("<IsMultiCurrencyOn>false</IsMultiCurrencyOn>",
        "<IsMultiCurrencyOn>true</IsMultiCurrencyOn><HomeCurrencyRef><ListID>1</ListID><FullName>#{home_currency}</FullName></HomeCurrencyRef>")
    end
    xml
  end

  # The recorded answer, made out to the posting under way.
  def posting_answer(name)
    file_fixture("quickbooks/#{name}.xml").read.gsub("REQUEST", request_id_under_way)
  end

  def request_id_under_way
    (@item.reload.web_connector_session&.posting || @item.postings.recent.first)&.request_id || "0" * 20
  end

  def result_answer(request, code: 0, severity: code.zero? ? "Info" : "Error", message: "Status OK", content: "", request_id: nil)
    request_id ||= request_id_under_way if request.match?(/\A(Check|Deposit)/)
    %(<?xml version="1.0" ?><QBXML><QBXMLMsgsRs><#{request}Rs #{%(requestID="#{request_id}") if request_id} statusCode="#{code}" statusSeverity="#{severity}" ) +
      %(statusMessage="#{message}">#{content}</#{request}Rs></QBXMLMsgsRs></QBXML>)
  end

  def account_ret(name, type, active: true, id: "ID-#{name}", currency: nil)
    "<AccountRet><ListID>#{id}</ListID><Name>#{name.split(":").last}</Name><FullName>#{name}</FullName><IsActive>#{active}</IsActive>" \
      "<AccountType>#{type}</AccountType>#{"<CurrencyRef><FullName>#{currency}</FullName></CurrencyRef>" if currency}</AccountRet>"
  end

  # A company file that keeps what it is told, and remembers message sets.
  class FakeQuickbooks
    attr_reader :accounts, :transactions, :requests
    attr_accessor :page_size

    def initialize(accounts = {})
      @accounts = accounts
      @transactions = []
      @requests = []
      @answers = {}
    end

    # QuickBooks keeps only so many of them.
    def forget_message_sets
      @answers.clear
    end

    def process(request)
      requests << request
      message_set = Nokogiri::XML(request) { |config| config.strict }.at_xpath("/QBXML/QBXMLMsgsRq")
      id = message_set["newMessageSetID"]
      @answers.delete(message_set["oldMessageSetID"])
      return @answers.fetch(id).gsub(/<(\w+)Ret>.*<\/\1Ret>/m, "") if @answers.key?(id)

      content = message_set.elements.map { |element| respond(element) }.join
      answer = %(<?xml version="1.0" ?><QBXML><QBXMLMsgsRs#{%( newMessageSetID="#{id}") if id} messageSetStatusCode="0">#{content}</QBXMLMsgsRs></QBXML>)
      @answers[id] = answer if id
      answer
    end

    private
      def respond(element)
        case element.name
        when "HostQueryRq" then result("HostQuery", "<HostRet/>")
        when "AccountQueryRq" then query(element.xpath("./FullName").map(&:text))
        when "AccountAddRq" then add_account(element)
        when /\A(\w+)AddRq\z/
          transactions << element
          result("#{$1}Add", "<#{$1}Ret><TxnID>T#{transactions.size}</TxnID></#{$1}Ret>", id: element["requestID"])
        when /\A(\w+)QueryRq\z/
          find_transactions($1, element)
        end
      end

      def query(names)
        found = names.filter_map { |name| accounts.find { |known, _| known.casecmp?(name) } }
        result("AccountQuery", found.map { |name, type| account(name, type) }.join, code: found.size == names.size ? 0 : 500, severity: "Warn")
      end

      def add_account(element)
        parent = element.at_xpath(".//ParentRef/ListID")&.text&.delete_prefix("ID-")
        name = [ parent, element.at_xpath(".//Name").text ].compact.join(":")
        accounts[name] = element.at_xpath(".//AccountType").text
        result("AccountAdd", account(name, accounts[name]))
      end

      def account(name, type)
        name = ERB::Util.html_escape_once(name)
        "<AccountRet><ListID>ID-#{name}</ListID><FullName>#{name}</FullName><IsActive>true</IsActive><AccountType>#{type}</AccountType></AccountRet>"
      end

      def find_transactions(type, query)
        # Nothing here says when a transaction was changed, so all count as recent.
        from, to = %w[From To].map { |edge| query.at_xpath("./TxnDateRangeFilter/#{edge}TxnDate")&.text }
        found = transactions.each_with_index.select { |element, _| element.name == "#{type}AddRq" && (!from || element.at_xpath(".//TxnDate").text.between?(from, to)) }
        offset = query["iteratorID"].to_i
        remaining = [ found.size - offset - (page_size || found.size), 0 ].max
        found = found.drop(offset).first(page_size || found.size)
        iterator = { id: (offset + found.size).to_s, remaining: remaining } if query["iterator"]
        records = found.map { |element, index| "<#{type}Ret><TxnID>T#{index + 1}</TxnID>#{element.at_xpath(".//Memo").to_xml}<TxnDate>#{element.at_xpath(".//TxnDate").text}</TxnDate><Amount>#{element.at_xpath(".//Amount").text}</Amount></#{type}Ret>" }
        result("#{type}Query", records.join, code: records.any? ? 0 : 1, id: query["requestID"], iterator: iterator)
      end

      def result(request, content, code: 0, severity: "Info", id: nil, iterator: nil)
        paging = %( iteratorID="#{iterator[:id]}" iteratorRemainingCount="#{iterator[:remaining]}") if iterator
        %(<#{request}Rs #{%(requestID="#{id}") if id}#{paging} statusCode="#{code}" statusSeverity="#{severity}" statusMessage="Status">#{content}</#{request}Rs>)
      end
  end

  # Runs one session to its end, as the Web Connector does.
  #
  # @return [Integer] the last progress reported
  def run_session(quickbooks, host_answer: company_answer)
    ticket = sign_in_web_connector
    progress = 0
    while progress.between?(0, 99)
      request = next_request(ticket, host_answer: host_answer)
      assert request.present?, last_error(ticket)
      progress = answer(ticket, quickbooks.process(request))
      host_answer = ""
    end
    close(ticket)
    progress
  end

  # Goes through the look for a posting that was sent before.
  def look_up(ticket, response)
    assert_match "QueryRq requestID", next_request(ticket, host_answer: company_answer)
    answer(ticket, response)
  end

  # Takes a session up to the request for the first posting.
  def reach_posting(quickbooks = FakeQuickbooks.new, host_answer: company_answer)
    ticket = sign_in_web_connector
    request = next_request(ticket, host_answer: host_answer)
    until request.empty? || request.include?("newMessageSetID")
      flunk "The run ended without a posting" if answer(ticket, quickbooks.process(request)) == 100
      request = next_request(ticket)
    end
    [ ticket, request ]
  end
end
