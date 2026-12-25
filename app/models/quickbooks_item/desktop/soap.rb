# The SOAP 1.1 messages the QuickBooks Web Connector exchanges with Sure.
module QuickbooksItem::Desktop::Soap
  ENVELOPE = "http://schemas.xmlsoap.org/soap/envelope/".freeze
  NAMESPACE = "http://developer.intuit.com/".freeze

  Malformed = Class.new(StandardError)
  Call = Data.define(:operation, :arguments)

  class << self
    # @param action [String] the SOAPAction header. It has to name the operation in
    #   the body, because sign-ins are throttled by this header.
    def parse(xml, action:)
      body = QuickbooksItem::Desktop::SafeXml.parse(xml).at_xpath("/soap:Envelope/soap:Body", soap: ENVELOPE)
      element = body&.elements&.first
      raise Malformed, "Unknown request" unless element&.namespace&.href == NAMESPACE &&
        QuickbooksItem::Desktop::WebService::OPERATIONS.key?(element.name)
      raise Malformed, "SOAPAction does not match the request" unless action.to_s.match?(/\A\s*"?#{Regexp.escape(NAMESPACE + element.name)}"?\s*\z/)

      parameters = QuickbooksItem::Desktop::WebService::OPERATIONS.fetch(element.name).parameters
      Call.new(operation: element.name, arguments: parameters.to_h { |name| [ name, element.at_xpath("./intuit:#{name}", intuit: NAMESPACE)&.text ] })
    rescue QuickbooksItem::Desktop::SafeXml::Invalid => error
      raise Malformed, error.message
    end

    # The ticket of a body that is not all there yet, to decide whether to read on.
    # Only a hint: the whole body is parsed, and its ticket checked, afterwards.
    def ticket_in(beginning)
      beginning.scrub[%r{<(?:[\w.-]+:)?ticket(?:\s[^<>]*)?>\s*([\w-]{1,64})\s*</}, 1]
    end

    def response(operation, result)
      envelope do |xml|
        xml.public_send(:"#{operation}Response", xmlns: NAMESPACE) do
          xml.public_send(:"#{operation}Result") do
            result.is_a?(Array) ? result.each { |value| xml.string(value) } : xml.text(result.to_s)
          end
        end
      end
    end

    def fault(code, message)
      envelope do |xml|
        xml["soap"].Fault do
          # SOAP 1.1 leaves the parts of a fault without a namespace.
          { "faultcode" => "soap:#{code}", "faultstring" => message }.each do |name, value|
            xml.parent.add_child(xml.doc.create_element(name, value)).namespace = nil
          end
        end
      end
    end

    private
      def envelope(&block)
        Nokogiri::XML::Builder.new(encoding: "utf-8") do |xml|
          xml["soap"].Envelope("xmlns:soap" => ENVELOPE) do
            xml["soap"].Body { yield xml }
          end
        end.to_xml(save_with: Nokogiri::XML::Node::SaveOptions::AS_XML)
      end
  end
end
