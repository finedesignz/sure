# Finds the QuickBooks account that stands for each Sure account and category,
# and creates the ones the company does not have.
#
# An account the user picked, or one found or made before, is used as is.
# Otherwise an existing account with the same name and a fitting type is taken,
# and only then a new one is made. QuickBooks keeps accounts and categories in
# one chart with unique names, so when another kind of account has the name the
# new one gets " (Sure)".
class Quickbooks::Chart
  PROFIT_AND_LOSS_TYPES = [ "Expense", "Other Expense", "Cost of Goods Sold", "Income", "Other Income" ].freeze
  ASSET_TYPES = [ "Bank", "Other Current Asset", "Fixed Asset", "Other Asset" ].freeze
  LIABILITY_TYPES = [ "Credit Card", "Other Current Liability", "Long Term Liability" ].freeze

  # The type a new account gets, by accountable type.
  ACCOUNT_TYPES = {
    "Depository" => "Bank",
    "CreditCard" => "Credit Card",
    "Property" => "Fixed Asset",
    "Vehicle" => "Fixed Asset",
    "Loan" => "Long Term Liability",
    "OtherLiability" => "Other Current Liability"
  }.tap { |types| types.default = "Other Asset" }.freeze

  SYNTHETIC = {
    Quickbooks::Ledger::UNCATEGORIZED_EXPENSE => [ "Uncategorized Expense", "Expense", PROFIT_AND_LOSS_TYPES ],
    Quickbooks::Ledger::UNCATEGORIZED_INCOME => [ "Uncategorized Income", "Income", PROFIT_AND_LOSS_TYPES ],
    Quickbooks::Ledger::TRANSFERS => [ "Transfers", "Other Current Asset", ASSET_TYPES ]
  }.freeze

  NAME_LIMIT = 100

  # The types that may stand for an account, for the setup page and for
  # matching by name.
  def self.fitting_types(accountable_type)
    case accountable_type
    when "Depository" then [ "Bank" ]
    when "CreditCard" then [ "Credit Card" ]
    when "Loan", "OtherLiability" then LIABILITY_TYPES
    else ASSET_TYPES
    end
  end

  # lines decide whether a new category account is income or expense.
  def initialize(connection, lines: [])
    @connection = connection
    @lines = lines
  end

  # @return [Hash] the reference QuickBooks takes in a transaction
  def reference(source_key)
    account = mapped[source_key] || resolve(source_key)
    { value: account.remote_id, name: account.remote_name }
  end

  private
    attr_reader :connection, :lines

    delegate :family, to: :connection

    # Without those of accounts and categories since deleted, whose QuickBooks
    # account is free to stand for one of the same name again.
    def mapped
      @mapped ||= begin
        known = family.accounts.pluck(:id).map { |id| "account:#{id}" } + family.categories.pluck(:id).map { |id| "category:#{id}" } + SYNTHETIC.keys
        connection.ledger_accounts.where.not(source_key: known).delete_all
        connection.ledger_accounts.reload.index_by(&:source_key)
      end
    end

    def resolve(source_key)
      kind, id = source_key.split(":", 2)

      case kind
      when "account"
        account = family.accounts.find(id)
        obtain(source_key, account.name, ACCOUNT_TYPES[account.accountable_type], self.class.fitting_types(account.accountable_type))
      when "category"
        resolve_category(source_key, family.categories.find(id))
      else
        obtain(source_key, *SYNTHETIC.fetch(kind))
      end
    end

    def resolve_category(source_key, category)
      parent = mapped["category:#{category.parent_id}"] || resolve("category:#{category.parent_id}") if category.parent_id
      # QuickBooks wants a sub-account to share its parent's type.
      type = remote_type(parent) || (income_only?(category.parent || category) ? "Income" : "Expense")

      obtain(source_key, category.name, type, PROFIT_AND_LOSS_TYPES, parent: parent)
    end

    def remote_type(ledger_account)
      return unless ledger_account

      remote_accounts.find { |account| account["Id"] == ledger_account.remote_id }&.fetch("AccountType", nil)
    end

    # Income only if every line of the category and its children comes in.
    def income_only?(category)
      keys = [ category, *category.subcategories ].map { |record| "category:#{record.id}" }
      used = lines.select { |line| keys.include?(line.other_key) }
      used.any? && used.all? { |line| line.cents.negative? }
    end

    def obtain(source_key, name, type, fitting, parent: nil)
      name = clean(name)
      remote = find_remote(name, fitting, parent) || create(source_key, name, type, fitting, parent)

      mapped[source_key] = connection.ledger_accounts.create!(source_key: source_key, remote_id: remote["Id"], remote_name: remote["FullyQualifiedName"] || remote["Name"])
    end

    # Never one that already stands for something else, so two Sure accounts
    # of one name do not end up in one register.
    def find_remote(name, fitting, parent)
      path = [ parent&.remote_name, name ].compact.join(":").downcase
      taken = mapped.values.to_set(&:remote_id)

      remote_accounts.find do |account|
        (account["FullyQualifiedName"] || account["Name"]).downcase == path && fitting.include?(account["AccountType"]) && !taken.include?(account["Id"])
      end
    end

    def create(source_key, name, type, fitting, parent)
      path_prefix = parent && "#{parent.remote_name}:"
      used = remote_accounts.to_set { |account| (account["FullyQualifiedName"] || account["Name"]).downcase }
      name = with_suffix(name, " (Sure)") if used.include?("#{path_prefix}#{name}".downcase)
      name = with_suffix(name, " #{source_key.last(6)}") if used.include?("#{path_prefix}#{name}".downcase)

      body = { Name: name, AccountType: type }
      body.merge!(SubAccount: true, ParentRef: { value: parent.remote_id }) if parent
      # The same for every attempt at this account, so one made just before a
      # crash is returned rather than made again.
      request_id = Digest::UUID.uuid_v5(Digest::UUID::URL_NAMESPACE, [ connection.id, connection.realm_id, source_key, body.to_json ].join("|"))

      remote = connection.with_access_token { |token| connection.provider.create(token, connection.realm_id, "Account", body, request_id: request_id) }
      remote = remote.slice("Id", "Name", "FullyQualifiedName", "AccountType")
      # Kept, so the setup page can offer it at once.
      connection.update!(remote_accounts: remote_accounts + [ remote ])
      remote_accounts << remote
      remote
    end

    def remote_accounts
      @remote_accounts ||= connection.remote_accounts.dup
    end

    # QuickBooks refuses double quotes and colons in an account name.
    def clean(name)
      name.to_s.tr('"', "'").tr(":", "-").squish.first(NAME_LIMIT).strip.presence || "Unnamed"
    end

    def with_suffix(name, suffix)
      "#{name.first(NAME_LIMIT - suffix.length)}#{suffix}"
    end
end
