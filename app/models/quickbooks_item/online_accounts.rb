# Finds the QuickBooks Online account behind a mapping, creating it when the
# company has none by that name. Lasts for one sync: it reads the company's
# chart once, and only if a mapping has no QuickBooks id yet.
class QuickbooksItem::OnlineAccounts
  # What Sure creates, as [AccountType, AccountSubType].
  NEW_ACCOUNT_TYPES = {
    "bank" => [ "Bank", "Checking" ],
    "credit_card" => [ "Credit Card", nil ],
    "expense" => [ "Expense", nil ],
    "income" => [ "Income", nil ],
    "clearing" => [ "Other Current Asset", "OtherCurrentAssets" ]
  }.freeze
  REGISTER_TYPES = { "bank" => "Bank", "credit_card" => "Credit Card" }.freeze
  # A category may point at anything else, such as an owner's draw.
  NOT_FOR_CATEGORIES = [ "Bank", "Credit Card", "Accounts Receivable", "Accounts Payable" ].freeze
  # A transfer leg posted there would count as money spent or earned.
  NOT_FOR_CLEARING = (NOT_FOR_CATEGORIES + [ "Income", "Other Income", "Expense", "Other Expense", "Cost of Goods Sold" ]).freeze
  DUPLICATE_NAME = "6240".freeze

  # Nothing can post to the mapping until someone changes it, or its account in QuickBooks.
  class Unusable < StandardError
    attr_reader :mapping

    def initialize(mapping, message)
      super(message)
      @mapping = mapping
    end
  end

  # The member stopped sending before an account was created.
  class SendingStopped < StandardError; end

  # The mapping was renamed while its old name was being looked up.
  class Renamed < StandardError; end

  # QuickBooks didn't say whether it created the mapping's account.
  class Unavailable < Unusable; end

  # @param still_wanted [Proc] asked before an account is created
  def initialize(item, still_wanted: -> { true })
    @item = item
    @still_wanted = still_wanted
  end

  # @return [String] the QuickBooks account id
  def id_for(mapping)
    return mapping.remote_id if mapping.remote_id.present?

    name = mapping.remote_name
    account = find(name) || create_path(mapping)
    check!(mapping, account)
    mapping.with_lock do
      raise Renamed if mapping.remote_name != name

      mapping.update!(remote_id: account["Id"])
    end
    mapping.remote_id
  end

  # Has these looked up again, in a chart read afresh.
  def forget(mappings)
    @chart = nil
    mappings.each { |mapping| mapping.update!(remote_id: nil) }
  end

  private
    attr_reader :item

    def find(name)
      chart[name.downcase]
    end

    def chart
      @chart ||= item.with_online_api { |api, token, realm| api.query_all(token, realm, "Account", where: "Active in (true, false)") }
        .index_by { |account| account["FullyQualifiedName"].to_s.downcase }
    end

    def check!(mapping, account)
      name = mapping.remote_name
      raise Unusable.new(mapping, I18n.t("quickbooks_items.online.account_inactive", name: name)) if account["Active"] == false

      # An amount sent to an account in another currency is read as that currency.
      currency = account.dig("CurrencyRef", "value")
      raise Unusable.new(mapping, I18n.t("quickbooks_items.online.account_wrong_currency", name: name, currency: currency)) if currency.present? && currency != item.currency

      expected = REGISTER_TYPES[mapping.kind]
      refused = mapping.clearing? ? NOT_FOR_CLEARING : NOT_FOR_CATEGORIES
      usable = expected ? account["AccountType"] == expected : refused.exclude?(account["AccountType"])
      raise Unusable.new(mapping, I18n.t("quickbooks_items.online.account_wrong_type", name: name, type: account["AccountType"])) unless usable
    end

    # Creates each missing level of "Parent:Child", from the top.
    def create_path(mapping)
      type, subtype = NEW_ACCOUNT_TYPES.fetch(mapping.kind)
      segments = mapping.remote_name.split(":")
      segments.each_index.reduce(nil) do |parent, index|
        path = segments.first(index + 1).join(":")
        find(path) || create(mapping, path, { "Name" => segments[index], "AccountType" => type, "AccountSubType" => subtype,
                                     "ParentRef" => (parent && { "value" => parent["Id"] }) }.compact)
      end
    end

    def create(mapping, path, attributes)
      raise SendingStopped unless @still_wanted.call

      chart[path.downcase] = item.with_online_api { |api, token, realm| api.create(token, realm, "Account", attributes.to_json) }
    rescue Provider::QuickbooksOnline::Error => error
      raise if error.reauthorize? || error.type == :rate_limited
      raise Unavailable.new(mapping, I18n.t("quickbooks_items.online.account_not_created", name: path, message: error.message)) unless error.refused?

      # An earlier attempt may have got through although its answer didn't.
      @chart = nil if error.code == DUPLICATE_NAME
      find(path) || raise(Unusable.new(mapping, I18n.t("quickbooks_items.online.account_not_created", name: path, message: error.message)))
    end
end
