# Decides which QuickBooks account each Sure account and category posts to, and
# remembers the decision as a QuickbooksMapping.
#
# QuickBooks keeps accounts and categories in one chart, so new names come from
# one case-insensitive namespace: the first holder keeps the plain name, a later
# category gets " (Category)" and any other clash gets a short id. Someone may
# then point a mapping at another account, including one that is already used.
class QuickbooksItem::ChartOfAccounts
  UNCATEGORIZED = {
    QuickbooksMapping::UNCATEGORIZED_EXPENSE => [ "expense", "Uncategorized Expense" ],
    QuickbooksMapping::UNCATEGORIZED_INCOME => [ "income", "Uncategorized Income" ]
  }.freeze
  CLEARING_NAME = "Transfers".freeze

  def initialize(item)
    @item = item
  end

  # Creates the mappings a member reviews before anything is sent. Accounts
  # start switched off: nothing leaves Sure until its account is chosen.
  def prepare!
    synthetic_mappings
    item.selectable_accounts.sort_by { |account| [ account.created_at, account.id ] }.each { |account| for_account(account) }
    item.planner.categories.sort_by { |category| [ category.created_at, category.id ] }.each { |category| for_category(category) }
  end

  def for_account(account)
    find_or_create(QuickbooksMapping.key_for(account)) do
      { kind: QuickbooksItem::ACCOUNT_TYPES.fetch(account.accountable_type),
        remote_name: allocate(account.name, account.id),
        enabled: false }
    end
  end

  def for_category(category)
    find_or_create(QuickbooksMapping.key_for(category)) do
      parent = for_category(category.parent) if category.parent
      # QuickBooks requires a sub-account to share its parent's type.
      { kind: parent ? parent.kind : category_kind(category),
        remote_name: allocate(category.name, category.id, parent: parent, category: true) }
    end
  end

  # A mapping that exists already, or one of the fixed ones. The clearing account
  # holds one leg of a transfer whose other leg is not sent with it. When that
  # leg follows on its own, the two cancel out there.
  def for_key(key)
    synthetic_mappings[key] || item.mappings.find_by!(key: key)
  end

  # Whether #for_key can answer. A leg sent through another connection to the same
  # company may have used a category this one doesn't have.
  def known?(key)
    synthetic_mappings.key?(key) || item.mappings.exists?(key: key)
  end

  private
    attr_reader :item

    def synthetic_mappings
      @synthetic_mappings ||= UNCATEGORIZED.merge(QuickbooksMapping::TRANSFER_CLEARING => [ "clearing", CLEARING_NAME ])
        .to_h { |key, (kind, name)| [ key, find_or_create(key) { { kind: kind, remote_name: allocate(name, key) } } ] }
    end

    def find_or_create(key)
      item.mappings.find_by(key: key) || item.with_lock do
        item.mappings.find_by(key: key) || item.mappings.create!(key: key, **yield)
      end
    end

    # A category is income only while nothing in it, or under it, was ever spent.
    def category_kind(category)
      spent = Entry.joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
        .where(account_id: item.selectable_accounts.select(:id), excluded: false)
        .where(transactions: { category_id: [ category.id, *category.subcategories.map(&:id) ] })
        .where("entries.amount > 0")
      spent.exists? ? "expense" : "income"
    end

    def allocate(name, id, parent: nil, category: false)
      base = item.clean_account_name(name.to_s.tr(":", "-")).presence || "Unnamed"
      short_id = id.to_s.first(6)
      suffixes = [ "", (" (Category)" if category && parent.nil?), " (#{short_id})" ].compact
      numbered = (2..).lazy.map { |number| " (#{short_id}-#{number})" }

      (suffixes.lazy + numbered).each do |suffix|
        segment = "#{base.first(item.name_limit - suffix.length).rstrip}#{suffix}"
        full_name = [ parent&.remote_name, segment ].compact.join(":")
        return full_name unless taken?(full_name)
      end
    end

    def taken?(name)
      item.mappings.where("LOWER(remote_name) = ?", name.downcase).exists?
    end
end
