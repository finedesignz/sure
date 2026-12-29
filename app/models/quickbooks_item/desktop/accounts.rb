# The QuickBooks accounts looked up so far in a session, by name, and what they
# mean for a mapping: use one, or add one that is missing.
class QuickbooksItem::Desktop::Accounts
  # The mapping's name can't be used as it is. The message is for the member.
  class Unusable < StandardError
    attr_reader :mapping

    def initialize(message, mapping:)
      super(message)
      @mapping = mapping
    end
  end

  NEW_TYPES = {
    "bank" => "Bank", "credit_card" => "CreditCard", "expense" => "Expense", "income" => "Income", "clearing" => "OtherCurrentAsset"
  }.freeze
  # Types that need more than an amount to post to, or take no postings at all.
  # Any other will do for a category: some belong under, say, Equity.
  RESERVED_TYPES = %w[Bank CreditCard AccountsReceivable AccountsPayable NonPosting].freeze
  # A transfer leg posted there would count as money spent or earned.
  NOT_FOR_CLEARING = (RESERVED_TYPES + %w[Income OtherIncome Expense OtherExpense CostOfGoodsSold]).freeze

  # @param known [Hash] what an earlier call of the session left in #known
  def initialize(known, home_currency_name: nil)
    @known = known
    @home_currency_name = home_currency_name
  end

  attr_reader :known

  # Names of these mappings, and of their parents, not looked up yet.
  def unknown_names(mappings)
    mappings.flat_map { |mapping| paths(mapping) }.uniq(&:downcase).reject { |path| known.key?(path.downcase) }
  end

  # Remembers an answer about `names`. Those it lacks don't exist.
  def learn(names, records)
    names.each { |name| known[name.downcase] = nil }
    records.each { |record| store(value(record, "FullName"), record) }
  end

  # Has them looked up again, with their parents.
  def forget(mappings)
    mappings.flat_map { |mapping| paths(mapping) }.each { |path| known.delete(path.downcase) }
  end

  def added(name, record)
    record ? store(name, record) : known.delete(name.downcase)
  end

  # The next account to add for a mapping, parents first.
  #
  # @return [Hash, nil] nil when the mapping's account exists
  def missing(mapping)
    parent = nil
    paths(mapping).each do |path|
      account = known[path.downcase]
      return addition(mapping, path, parent) if account.nil?

      unusable(mapping, :no_id, name: path) if account["id"].blank?
      check_active(mapping, path, account)
      parent = account
    end
    nil
  end

  # @return [String] QuickBooks' id of the mapping's account
  def id_for(mapping)
    path = paths(mapping).last
    account = known.fetch(path.downcase)
    check_type(mapping, path, account["type"])
    check_currency(mapping, path, account["currency"])
    account["id"]
  end

  private
    attr_reader :home_currency_name

    def addition(mapping, path, parent)
      type = NEW_TYPES.fetch(mapping.kind)
      if parent && parent["type"] != type
        unusable(mapping, :parent_type, name: path, parent: path.rpartition(":").first, type: type_name(parent["type"]))
      end

      { full_name: path, name: path.rpartition(":").last, type: type, parent_id: parent&.fetch("id") }
    end

    def check_active(mapping, path, account)
      unusable(mapping, :inactive, name: path) unless account["active"]
    end

    def check_type(mapping, path, type)
      register = mapping.bank? || mapping.credit_card?
      refused = mapping.clearing? ? NOT_FOR_CLEARING : RESERVED_TYPES
      fits = register ? type == NEW_TYPES.fetch(mapping.kind) : refused.exclude?(type)
      return if fits

      reason = register || mapping.clearing? ? :"#{mapping.kind}_type" : :category_type
      unusable(mapping, reason, name: path, type: type_name(type))
    end

    # An amount sent to an account in another currency is read as that currency.
    def check_currency(mapping, path, currency)
      return if home_currency_name.nil? || currency.nil? || currency == home_currency_name

      unusable(mapping, :currency, name: path, currency: currency)
    end

    # "Travel:Hotels" => [ "Travel", "Travel:Hotels" ]
    def paths(mapping)
      segments = mapping.remote_name.split(":").map { |segment| QuickbooksItem::Desktop::Qbxml.text(segment) }
      unusable(mapping, :blank_name, name: mapping.remote_name) if segments.any?(&:blank?)

      segments.each_index.map { |index| segments[..index].join(":") }
    end

    def store(name, record)
      known[name.downcase] = {
        "id" => value(record, "ListID"), "type" => value(record, "AccountType"),
        "active" => value(record, "IsActive") != "false", "currency" => value(record, "CurrencyRef/FullName")
      }
    end

    def value(record, path)
      record.at_xpath("./#{path}")&.text
    end

    # "OtherCurrentAsset" => "Other Current Asset", as QuickBooks shows it.
    def type_name(type)
      type.to_s.gsub(/(?<=[a-z])(?=[A-Z])/, " ")
    end

    def unusable(mapping, reason, **details)
      raise Unusable.new(I18n.t("quickbooks_desktop.accounts.#{reason}", **details), mapping: mapping)
    end
end
