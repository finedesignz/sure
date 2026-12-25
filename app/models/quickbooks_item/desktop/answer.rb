# QuickBooks' qbXML answer to one message set.
class QuickbooksItem::Desktop::Answer
  # What QuickBooks says about one request.
  Result = Data.define(:code, :severity, :message, :node) do
    def ok?
      code == "0"
    end

    # The 3000s say a request broke a rule and was not carried out. The one
    # exception is 3231, about a request QuickBooks never looked at. Everything
    # else, such as an internal error, leaves open what was stored.
    def refused?
      severity.casecmp?("error") && code.match?(/\A3\d{3}\z/) && code != "3231"
    end

    # The record is open somewhere, or the login QuickBooks runs under may not
    # change this company: nothing to do with the transaction itself.
    def refused_for_now?
      refused? && code.in?(%w[3175 3176 3260 3261 3263])
    end

    def reference_missing?
      code.in?(%w[3120 3130 3140])
    end

    def records(name)
      node.xpath("./#{name}Ret")
    end

    def transaction_id(type)
      records(type).first&.at_xpath("./TxnID")&.text.presence
    end
  end

  Company = Data.define(:name, :stamps, :closing_date, :home_currency_name)

  def initialize(xml)
    @document = QuickbooksItem::Desktop::SafeXml.parse(xml)
  end

  # @param request [String] such as "CheckAdd"
  # @return [Result, nil] nil when the answer does not mention it
  def result(request)
    node = @document.at_xpath("/QBXML/QBXMLMsgsRs/#{request}Rs")
    return unless node

    Result.new(code: node["statusCode"].to_s, severity: node["statusSeverity"].to_s, message: node["statusMessage"].to_s, node: node)
  end

  # Why QuickBooks did not get to the requests at all.
  def message_set_status
    message_set = @document.at_xpath("/QBXML/QBXMLMsgsRs")
    [ message_set&.[]("messageSetStatusCode"), message_set&.[]("messageSetStatusMessage") || message_set&.[]("statusMessage") ]
  end

  # @return [Company, nil] nil when the name or the preferences are missing
  def company
    company = result("CompanyQuery")&.records("Company")&.first
    preferences = result("PreferencesQuery")&.records("Preferences")&.first
    name = company&.at_xpath("./CompanyName")&.text.presence
    return unless name && preferences

    currency = preferences.at_xpath("./MultiCurrencyPreferences")
    Company.new(
      name: name,
      stamps: company.xpath("./DataExtRet[DataExtName='FileID']/DataExtValue").map { |value| value.text.strip.upcase },
      closing_date: preferences.at_xpath("./AccountingPreferences/ClosingDate")&.text.presence&.to_date,
      home_currency_name: (currency.at_xpath("./HomeCurrencyRef/FullName")&.text.to_s if currency&.at_xpath("./IsMultiCurrencyOn")&.text == "true")
    )
  end
end
