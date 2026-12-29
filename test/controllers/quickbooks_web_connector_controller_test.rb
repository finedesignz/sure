require "test_helper"

class QuickbooksWebConnectorControllerTest < ActionDispatch::IntegrationTest
  include QuickbooksDesktopTestHelper

  setup do
    @item = create_desktop_item
  end

  test "describes the service" do
    get "/quickbooks/web_connector?wsdl"

    assert_response :success
    assert_equal "text/xml", response.media_type
    wsdl = Nokogiri::XML(response.body) { |config| config.strict }
    intuit = %w[authenticate clientVersion closeConnection connectionError getLastError receiveResponseXML sendRequestXML serverVersion]
    assert_equal intuit, wsdl.xpath("//wsdl:portType/wsdl:operation/@name").map(&:value).sort
    assert_equal "QBWebConnectorSvc", wsdl.at_xpath("//wsdl:service/@name").value
    assert_equal quickbooks_web_connector_url, wsdl.at_xpath("//soap:address/@location").value
  end

  test "carries a session from sign-in to closing" do
    create_settled_transaction(name: "Café & bar")
    quickbooks = FakeQuickbooks.new

    ticket, company = call("authenticate", strUserName: @item.web_connector_username, strPassword: @password).xpath(".//i:string", i: soap::NAMESPACE).map(&:text)
    assert_equal "", company
    host_answer = company_answer
    progress = 0
    until progress == 100
      request = call("sendRequestXML", ticket: ticket, strHCPResponse: host_answer, strCompanyFileName: COMPANY_FILE,
                     qbXMLCountry: "US", qbXMLMajorVers: 16, qbXMLMinorVers: 0).text
      progress = call("receiveResponseXML", ticket: ticket, response: quickbooks.process(request), hresult: "", message: "").text.to_i
      assert_includes 1..100, progress
      host_answer = ""
    end
    assert_equal "OK", call("closeConnection", ticket: ticket).text

    assert_match(/\ACafé & bar \[Sure \h{20}\]\z/, quickbooks.transactions.sole.at_xpath(".//Memo").text)
    assert @item.postings.sole.sent?
    assert @item.reload.web_connector_seen_at
  end

  test "answers the version calls" do
    assert_equal "1.0", call("serverVersion").text
    assert_equal "", call("clientVersion", strVersion: "2.3.0.215").text
  end

  test "a wrong name and a wrong password look the same" do
    wrong = [
      { strUserName: @item.web_connector_username, strPassword: "wrong" },
      { strUserName: "nobody", strPassword: @password },
      { strUserName: "", strPassword: "" }, {}
    ]

    wrong.each do |credentials|
      ticket, answer = call("authenticate", **credentials).xpath(".//i:string", i: soap::NAMESPACE).map(&:text)
      assert_match(/\A\h{8}-/, ticket)
      assert_equal "nvu", answer
    end
    assert_nil @item.reload.web_connector_seen_at
  end

  test "a disconnected connection can't sign in" do
    @item.disconnect!

    assert_equal "nvu", call("authenticate", strUserName: @item.web_connector_username, strPassword: @password).xpath(".//i:string", i: soap::NAMESPACE).last.text
  end

  test "refuses document types, so no file or address is ever read" do
    attack = <<~XML
      <?xml version="1.0"?><!DOCTYPE x [<!ENTITY file SYSTEM "file:///etc/passwd">]>
      <s:Envelope xmlns:s="#{soap::ENVELOPE}"><s:Body><clientVersion xmlns="#{soap::NAMESPACE}"><strVersion>&file;</strVersion></clientVersion></s:Body></s:Envelope>
    XML

    [ attack, attack.encode("UTF-16") ].each do |body|
      post_soap("clientVersion", body)
      assert_fault "Client"
      assert_no_match(/root:/, response.body)
    end
  end

  test "refuses document types inside QuickBooks' answer" do
    create_settled_transaction
    ticket, = reach_posting

    assert_equal "-1", call("receiveResponseXML", ticket: ticket, response: '<!DOCTYPE x [<!ENTITY e "x">]><QBXML>&e;</QBXML>', hresult: "", message: "").text
    assert @item.postings.sole.sending?
  end

  test "answers malformed calls with a fault" do
    post_soap("authenticate", "not xml")
    assert_fault "Client"

    post_soap("authenticate", "")
    assert_fault "Client"

    post_soap("destroyEverything", envelope("destroyEverything"))
    assert_fault "Client"
  end

  test "refuses a sign-in that hides from the throttle" do
    [ "", "#{soap::NAMESPACE}clientVersion", %(#{soap::NAMESPACE}"authenticate) ].each do |action|
      post quickbooks_web_connector_url, params: envelope("authenticate"), headers: { "CONTENT_TYPE" => "text/xml", "SOAPAction" => action }
      assert_fault "Client"
    end
  end

  test "reads a long body only for a run under way" do
    long = "x" * 100.kilobytes

    post_soap("authenticate", envelope("authenticate", strUserName: long, strPassword: ""))
    assert_response :content_too_large
    post_soap("receiveResponseXML", envelope("receiveResponseXML", ticket: SecureRandom.uuid, response: long))
    assert_response :content_too_large

    ticket = sign_in_web_connector
    assert_equal "-1", call("receiveResponseXML", ticket: ticket, response: long).text
    stub_const(QuickbooksWebConnectorController, :MAX_BODY_SIZE, 90.kilobytes) do
      post_soap("receiveResponseXML", envelope("receiveResponseXML", ticket: ticket, response: long))
    end
    assert_response :content_too_large
  end

  test "reads only the arguments an operation declares" do
    body = envelope("authenticate", strUserName: "name", strPassword: "password", ticket: "x", extra: "y")

    assert_equal({ "strUserName" => "name", "strPassword" => "password" }, soap.parse(body, action: "#{soap::NAMESPACE}authenticate").arguments)
  end

  test "an error inside Sure tells the caller nothing" do
    QuickbooksItem::Desktop::WebService.any_instance.stubs(:call).raises(RuntimeError, "secret detail")

    post_soap("serverVersion", envelope("serverVersion"))

    assert_fault "Server"
    assert_no_match "secret detail", response.body
  end

  test "logs neither the password nor the ticket" do
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output, level: :debug)
    Rails.logger.broadcast_to(logger)

    ticket = call("authenticate", strUserName: @item.web_connector_username, strPassword: @password).xpath(".//i:string", i: soap::NAMESPACE).first.text

    assert_no_match @password, output.string
    assert_no_match ticket, output.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  test "sign-ins are throttled by address, other calls are not" do
    throttle = Rack::Attack.throttles["quickbooks_web_connector/ip"].block
    request = ->(action) do
      Rack::Attack::Request.new(Rack::MockRequest.env_for("/quickbooks/web_connector", method: "POST", "REMOTE_ADDR" => "203.0.113.5", "HTTP_SOAPACTION" => action))
    end

    assert_equal "203.0.113.5", throttle.call(request.call(%("#{soap::NAMESPACE}authenticate")))
    assert_equal "203.0.113.5", throttle.call(request.call("#{soap::NAMESPACE}authenticate"))
    assert_nil throttle.call(request.call(%("#{soap::NAMESPACE}sendRequestXML")))
  end

  test "all calls are throttled by address, generously" do
    throttle = Rack::Attack.throttles["quickbooks_web_connector/calls"]
    request = ->(path) { Rack::Attack::Request.new(Rack::MockRequest.env_for("http://example.com", "REMOTE_ADDR" => "203.0.113.5").merge("PATH_INFO" => path)) }

    [ "/quickbooks/web_connector", "/quickbooks/web_connector/", "//quickbooks//web_connector" ].each do |path|
      assert_equal "203.0.113.5", throttle.block.call(request.call(path))
    end
    assert_nil throttle.block.call(request.call("/quickbooks_items"))
    assert_operator throttle.limit, :>=, 1000
  end

  private
    def soap
      QuickbooksItem::Desktop::Soap
    end

    def envelope(operation, **arguments)
      Nokogiri::XML::Builder.new(encoding: "utf-8") do |xml|
        xml["soap"].Envelope("xmlns:soap" => soap::ENVELOPE) do
          xml["soap"].Body do
            xml.public_send(operation, xmlns: soap::NAMESPACE) { arguments.each { |name, value| xml.public_send(name, value) } }
          end
        end
      end.to_xml
    end

    def post_soap(operation, body)
      post quickbooks_web_connector_url, params: body,
        headers: { "CONTENT_TYPE" => "text/xml; charset=utf-8", "SOAPAction" => %("#{soap::NAMESPACE}#{operation}") }
    end

    def call(operation, **arguments)
      post_soap(operation, envelope(operation, **arguments))
      assert_response :success
      result = Nokogiri::XML(response.body) { |config| config.strict }
        .at_xpath("/s:Envelope/s:Body/i:#{operation}Response/i:#{operation}Result", s: soap::ENVELOPE, i: soap::NAMESPACE)
      assert result, response.body
      result
    end

    def assert_fault(code)
      assert_response :internal_server_error
      assert_equal "soap:#{code}", Nokogiri::XML(response.body).at_xpath("/s:Envelope/s:Body/s:Fault/faultcode", s: soap::ENVELOPE)&.text
    end
end
