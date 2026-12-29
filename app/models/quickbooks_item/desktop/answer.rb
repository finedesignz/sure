# QuickBooks' qbXML answer to one message set.
class QuickbooksItem::Desktop::Answer
  # What QuickBooks says about one request.
  Result = Data.define(:code, :severity, :message, :node, :request_id, :message_set_id) do
    def ok?
      code == "0"
    end

    def error?
      severity.casecmp?("error")
    end

    # The 3000s say a request broke a rule and was not carried out. The one
    # exception is 3231, about a request QuickBooks never looked at. Everything
    # else, such as an internal error, leaves open what was stored.
    def refused?
      error? && code.match?(/\A3\d{3}\z/) && code != "3231"
    end

    # The record is open somewhere, or the login QuickBooks runs under may not
    # change this company: nothing to do with the transaction itself.
    def refused_for_now?
      refused? && (code.in?(%w[3175 3176]) || not_permitted?)
    end

    def not_permitted?
      code.in?(%w[3260 3261 3263])
    end

    # Whether this is about the posting asked about, not a late or mixed-up answer.
    # QuickBooks repeats the requestID. Should a repeated answer lack it, the message
    # set still names the posting, because each posting is sent in one of its own.
    # With neither, nothing says which posting it is about.
    def about?(posting)
      ids = [ request_id, message_set_id ].compact_blank
      ids.any? && ids.all?(posting.request_id)
    end

    # The id to ask for the next page with, or nil after the last one.
    def next_page
      node["iteratorID"].presence if node["iteratorRemainingCount"].to_i.positive?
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

    # Whether one of the transactions could be the posting with its memo edited:
    # the same amount and, unless `any_date`, the same day, and neither marked nor
    # known as another posting.
    def alike?(posting, type, known_ids: [], any_date: false)
      records(type).any? do |record|
        next if known_ids.include?(record.at_xpath("./TxnID")&.text)
        next if !any_date && record.at_xpath("./TxnDate")&.text.to_s != posting.date.iso8601

        amount = record.at_xpath("./Amount | ./DepositTotal | ./JournalDebitLine/Amount")&.text
        amount.to_d == posting.amount.round(2) && !QuickbooksPosting.marked?(record.xpath(".//Memo").map(&:text))
      end
    end

    # The transaction with this in a memo.
    def record_by_memo(type, tag)
      records(type).find { |record| record.xpath(".//Memo").any? { |memo| memo.text.include?(tag) } }
    end
  end

  # Without it, a posting could land in a closed period.
  UnreadableClosingDate = Class.new(StandardError)

  Company = Data.define(:name, :stamps, :closing_date, :home_currency_name)

  def initialize(xml)
    @document = QuickbooksItem::Desktop::SafeXml.parse(xml)
  end

  # @param request [String] such as "CheckAdd"
  # @return [Result, nil] nil when the answer does not mention it
  def result(request)
    node = @document.at_xpath("/QBXML/QBXMLMsgsRs/#{request}Rs")
    return unless node

    Result.new(code: node["statusCode"].to_s, severity: node["statusSeverity"].to_s, message: node["statusMessage"].to_s, node: node,
               request_id: node["requestID"], message_set_id: node.parent["newMessageSetID"])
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
      closing_date: read_date(preferences.at_xpath("./AccountingPreferences/ClosingDate")&.text),
      home_currency_name: (currency.at_xpath("./HomeCurrencyRef/FullName")&.text.to_s if currency&.at_xpath("./IsMultiCurrencyOn")&.text == "true")
    )
  end

  private
    def read_date(text)
      Date.strptime(text.strip, "%Y-%m-%d") if text.present?
    rescue Date::Error
      raise UnreadableClosingDate, text
    end
end
