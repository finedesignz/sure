# The service description. Names follow Intuit's own, which the Web Connector and
# its test tools know.
soap = QuickbooksItem::Desktop::Soap
operations = QuickbooksItem::Desktop::WebService::OPERATIONS
types = { "string" => "s:string", "int" => "s:int", "strings" => "tns:ArrayOfString" }

xml.instruct!
xml.wsdl :definitions, "xmlns:wsdl" => "http://schemas.xmlsoap.org/wsdl/", "xmlns:s" => "http://www.w3.org/2001/XMLSchema",
  "xmlns:soap" => "http://schemas.xmlsoap.org/wsdl/soap/", "xmlns:tns" => soap::NAMESPACE, "targetNamespace" => soap::NAMESPACE do
  xml.wsdl :types do
    xml.s :schema, elementFormDefault: "qualified", targetNamespace: soap::NAMESPACE do
      operations.each do |name, operation|
        xml.s :element, name: name do
          xml.s :complexType do
            xml.s :sequence do
              operation.parameters.each do |parameter|
                number = parameter.end_with?("Vers")
                xml.s :element, minOccurs: number ? 1 : 0, maxOccurs: 1, name: parameter, type: number ? "s:int" : "s:string"
              end
            end
          end
        end
        xml.s :element, name: "#{name}Response" do
          xml.s :complexType do
            xml.s :sequence do
              xml.s :element, minOccurs: operation.result == "int" ? 1 : 0, maxOccurs: 1, name: "#{name}Result", type: types.fetch(operation.result)
            end
          end
        end
      end
      xml.s :complexType, name: "ArrayOfString" do
        xml.s :sequence do
          xml.s :element, minOccurs: 0, maxOccurs: "unbounded", name: "string", nillable: true, type: "s:string"
        end
      end
    end
  end

  operations.each_key do |name|
    { "In" => name, "Out" => "#{name}Response" }.each do |direction, element|
      xml.wsdl(:message, name: "#{name}Soap#{direction}") { xml.wsdl :part, name: "parameters", element: "tns:#{element}" }
    end
  end

  xml.wsdl :portType, name: "QBWebConnectorSvcSoap" do
    operations.each_key do |name|
      xml.wsdl :operation, name: name do
        xml.wsdl :input, message: "tns:#{name}SoapIn"
        xml.wsdl :output, message: "tns:#{name}SoapOut"
      end
    end
  end

  xml.wsdl :binding, name: "QBWebConnectorSvcSoap", type: "tns:QBWebConnectorSvcSoap" do
    xml.soap :binding, transport: "http://schemas.xmlsoap.org/soap/http"
    operations.each_key do |name|
      xml.wsdl :operation, name: name do
        xml.soap :operation, soapAction: "#{soap::NAMESPACE}#{name}", style: "document"
        xml.wsdl(:input) { xml.soap :body, use: "literal" }
        xml.wsdl(:output) { xml.soap :body, use: "literal" }
      end
    end
  end

  xml.wsdl :service, name: "QBWebConnectorSvc" do
    xml.wsdl :port, name: "QBWebConnectorSvcSoap", binding: "tns:QBWebConnectorSvcSoap" do
      xml.soap :address, location: quickbooks_web_connector_url
    end
  end
end
