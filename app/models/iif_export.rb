# Renders a family's transactions as a QuickBooks Desktop IIF file.
#
# Every transaction becomes a TRNS/SPL pair booked against the Sure account it
# sits in, so the file balances by construction. Sure stores outflows as
# positive amounts; IIF books credits as negative, which makes the account line
# `-amount` and the split line `+amount` for every account type exported.
#
# Only depository and credit card accounts that the member can access, that
# reports include and that are not pending deletion are exported, in the
# family's own currency. Pending, excluded and split-parent entries are left
# out. A pending transfer suggestion is an ordinary transaction until confirmed.
#
# QuickBooks keeps accounts and categories in one chart, so names are made
# unique across both: a category that shares an account's name gets
# " (Category)", and names that still collide get a short id suffix. Both rules
# depend only on the family's accounts and categories, never on the date range,
# so a name stays the same from one export to the next.
class IifExport
  ACCOUNTABLE_TYPES = %w[Depository CreditCard].freeze
  UNCATEGORIZED_EXPENSE = "Uncategorized Expense".freeze
  UNCATEGORIZED_INCOME = "Uncategorized Income".freeze
  TRANSFER_CLEARING = "Transfers".freeze
  LINE_ENDING = "\r\n".freeze

  ACCOUNT_TYPES = {
    "Depository" => "BANK",
    "CreditCard" => "CCARD",
    "Investment" => "OASSET",
    "Crypto" => "OASSET",
    "Property" => "FIXASSET",
    "Vehicle" => "FIXASSET",
    "OtherAsset" => "OASSET",
    "Loan" => "LTLIAB",
    "OtherLiability" => "OCLIAB"
  }.freeze

  attr_reader :family, :start_date, :end_date

  def initialize(family, user:, start_date:, end_date:, account_ids: nil)
    @family = family
    @user = user
    @start_date = start_date
    @end_date = end_date
    @account_ids = account_ids
  end

  def filename
    "sure_quickbooks_#{start_date.strftime('%Y%m%d')}_to_#{end_date.strftime('%Y%m%d')}.iif"
  end

  # Entries left out because their currency differs from the family's, which
  # an IIF file cannot express.
  def skipped_foreign_currency_count
    load_entries
    @skipped_foreign_currency_count
  end

  def to_iif
    load_entries
    transactions = build_transactions

    lines = []
    lines << row("!ACCNT", "NAME", "ACCNTTYPE")
    account_rows(transactions).each { |name, type| lines << row("ACCNT", name, type) }
    lines << row("!TRNS", "TRNSTYPE", "DATE", "ACCNT", "NAME", "AMOUNT", "MEMO")
    lines << row("!SPL", "TRNSTYPE", "DATE", "ACCNT", "NAME", "AMOUNT", "MEMO")
    lines << row("!ENDTRNS")

    transactions.each do |txn|
      lines << row("TRNS", txn[:type], txn[:date], txn[:account], txn[:payee], format_cents(-txn[:cents]), txn[:memo])
      lines << row("SPL", txn[:type], txn[:date], txn[:split_account], txn[:payee], format_cents(txn[:cents]), txn[:memo])
      lines << row("ENDTRNS")
    end

    lines.join(LINE_ENDING) + LINE_ENDING
  end

  private
    # Accounts the member can open at all, of any type: the only accounts whose
    # names may appear in the file, including as the other side of a transfer.
    def accessible_accounts
      @accessible_accounts ||= family.accounts.accessible_by(@user).index_by(&:id)
    end

    def exported_accounts
      scope = family.accounts.accessible_by(@user)
        .historical
        .included_in_reports
        .where(accountable_type: ACCOUNTABLE_TYPES)
      scope = scope.where(id: @account_ids) if @account_ids.present?
      scope
    end

    def exported_account_ids
      @exported_account_ids ||= exported_accounts.pluck(:id).to_set
    end

    def load_entries
      return if @entries

      candidates = Entry
        .where(account_id: exported_account_ids.to_a, entryable_type: "Transaction", excluded: false)
        .where(date: start_date..end_date)
        .excluding_pending
        .excluding_split_parents
        .includes(:account)
        .preload(entryable: [ :merchant, { transfer_as_inflow: { outflow_transaction: { entry: :account } },
                                           transfer_as_outflow: { inflow_transaction: { entry: :account } } } ])
        .order(:date, :name, :id)
        .to_a

      @entries, foreign = candidates.partition { |entry| entry.currency == family.currency }
      @skipped_foreign_currency_count = foreign.size
    end

    def build_transactions
      @entries.filter_map do |entry|
        transaction = entry.entryable
        counterpart = counterpart_leg(transaction)

        # A confirmed transfer between two exportable legs is booked once, from
        # its outflow leg, whichever dates the legs fall on, so consecutive
        # exports never book it twice.
        next if counterpart && entry.amount.negative? && exportable_leg?(counterpart)

        cents = (entry.amount * 100).round.to_i
        next if cents.zero?

        {
          type: transaction_type(entry, counterpart),
          date: entry.date.strftime("%m/%d/%Y"),
          account: account_name(entry.account_id),
          account_type: ACCOUNT_TYPES.fetch(entry.account.accountable_type),
          split_account: counterpart ? transfer_account_name(counterpart) : category_name(transaction, cents),
          split_account_type: counterpart ? transfer_account_type(counterpart) : nil,
          payee: transaction.merchant&.name,
          memo: entry.name,
          cents: cents
        }
      end
    end

    # The other leg (a Transaction) of a confirmed transfer. A pending match is
    # only a suggestion and leaves both legs as the ordinary transactions they are.
    def counterpart_leg(transaction)
      transfer = transaction.transfer
      return unless transfer&.confirmed?

      transfer.inflow_transaction_id == transaction.id ? transfer.outflow_transaction : transfer.inflow_transaction
    end

    # Whether the other leg of a transfer is itself in the file's scope, so it
    # books the transfer and this leg need not.
    def exportable_leg?(leg)
      entry = leg.entry

      exported_account_ids.include?(entry.account_id) &&
        !entry.excluded? &&
        entry.currency == family.currency &&
        !leg.pending?
    end

    # A transfer to an account the member cannot open is booked against a
    # neutral clearing account, so the other account's name is never disclosed.
    def transfer_account_name(leg)
      account_id = leg.entry.account_id
      accessible_accounts.key?(account_id) ? account_name(account_id) : TRANSFER_CLEARING
    end

    def transfer_account_type(leg)
      account = accessible_accounts[leg.entry.account_id]
      account ? ACCOUNT_TYPES.fetch(account.accountable_type) : "OCASSET"
    end

    # CHECK and DEPOSIT are the native bank types and CREDIT CARD the native
    # charge type; everything that has no native type (card payments and
    # refunds, transfers) is a general journal entry.
    def transaction_type(entry, counterpart)
      return "GENERAL JOURNAL" if counterpart

      case entry.account.accountable_type
      when "Depository" then entry.amount.positive? ? "CHECK" : "DEPOSIT"
      when "CreditCard" then entry.amount.positive? ? "CREDIT CARD" : "GENERAL JOURNAL"
      end
    end

    def category_name(transaction, cents)
      name = category_names[transaction.category_id]
      return name if name

      cents.positive? ? UNCATEGORIZED_EXPENSE : UNCATEGORIZED_INCOME
    end

    # One name per account, unique among the member's accounts regardless of
    # case, so two accounts never merge into one QuickBooks account.
    def account_names
      @account_names ||= begin
        base_names = accessible_accounts.transform_values { |account| clean(account.name).tr(":", "-").presence || "Account" }
        duplicated = base_names.values.group_by(&:downcase).select { |_name, names| names.size > 1 }.keys.to_set

        base_names.to_h do |id, base|
          [ id, duplicated.include?(base.downcase) ? "#{base} (#{id.first(6)})" : base ]
        end
      end
    end

    def account_name(account_id)
      account_names.fetch(account_id)
    end

    # One path per category, parents first. A category sharing an account's name
    # (or one of the synthetic names) is renamed, and so is the later of two
    # categories that clean up to the same path.
    def category_names
      @category_names ||= begin
        categories = family.categories.to_a
        by_id = categories.index_by(&:id)
        reserved = (account_names.values + [ UNCATEGORIZED_EXPENSE, UNCATEGORIZED_INCOME, TRANSFER_CLEARING ]).to_set(&:downcase)
        taken = Set.new
        names = {}

        categories.sort_by { |category| [ depth(category, by_id), category.id ] }.each do |category|
          leaf = clean(category.name).tr(":", "-").presence || "Unnamed"
          parent_name = names[category.parent_id]
          path = parent_name ? "#{parent_name}:#{leaf}" : leaf
          path += " (Category)" if parent_name.nil? && reserved.include?(path.downcase)
          path += " (#{category.id.first(6)})" if taken.include?(path.downcase)

          taken << path.downcase
          names[category.id] = path
        end

        names
      end
    end

    def depth(category, by_id)
      category.parent_id && by_id[category.parent_id] ? 2 : 1
    end

    # Chart of accounts, parents before children. A category is income only if
    # every use of it (or of any child) is money coming in; any outflow makes it
    # an expense.
    def account_rows(transactions)
      rows = {}

      transactions.each do |txn|
        rows[txn[:account]] ||= txn[:account_type]
        rows[txn[:split_account]] ||= txn[:split_account_type] if txn[:split_account_type]
      end

      category_usage = transactions.reject { |txn| txn[:split_account_type] }.group_by { |txn| txn[:split_account] }
      category_usage.each do |name, txns|
        type = txns.all? { |txn| txn[:cents].negative? } ? "INC" : "EXP"
        segments = name.split(":")
        segments.each_index do |index|
          path = segments.first(index + 1).join(":")
          rows[path] = type if type == "EXP" || !rows.key?(path)
        end
      end

      rows.sort_by { |name, _type| name }
    end

    # The first field is the row keyword (or a "!" header keyword) and is
    # never user-supplied.
    def row(keyword, *fields)
      ([ keyword ] + fields.map { |field| clean(field) }).join("\t")
    end

    # IIF is tab-delimited with no escaping, so tabs and line breaks in
    # user-supplied names would corrupt the row; quotes and a leading "!"
    # change how QuickBooks reads a field.
    def clean(value)
      value.to_s.gsub(/[\t\r\n]+/, " ").tr('"', "'").strip.sub(/\A!+/, "").strip
    end

    def format_cents(cents)
      sign = cents.negative? ? "-" : ""
      "#{sign}#{cents.abs / 100}.#{(cents.abs % 100).to_s.rjust(2, '0')}"
    end
end
