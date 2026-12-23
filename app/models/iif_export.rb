# Renders a family's transactions as a QuickBooks Desktop IIF file.
#
# Every transaction becomes a TRNS/SPL pair booked against the Sure account it
# sits in, so the file balances by construction. Sure stores outflows as
# positive amounts; IIF books credits as negative, which makes the account line
# `-amount` and the split line `+amount` for every account type exported.
#
# Only depository and credit card accounts are exported, in the family's own
# currency, and pending, excluded and split-parent entries are left out. Names
# are used as they appear in Sure, so the QuickBooks chart of accounts is built
# from the !ACCNT block rather than matched against an existing one.
class IifExport
  ACCOUNTABLE_TYPES = %w[Depository CreditCard].freeze
  UNCATEGORIZED_EXPENSE = "Uncategorized Expense".freeze
  UNCATEGORIZED_INCOME = "Uncategorized Income".freeze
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
    def accounts
      scope = family.accounts.accessible_by(@user).where(accountable_type: ACCOUNTABLE_TYPES)
      scope = scope.where(id: @account_ids) if @account_ids.present?
      scope
    end

    def load_entries
      return if @entries

      candidates = Entry
        .where(account_id: accounts.select(:id), entryable_type: "Transaction", excluded: false)
        .where(date: start_date..end_date)
        .excluding_pending
        .excluding_split_parents
        .includes(:account)
        .preload(entryable: [ :category, :merchant, { transfer_as_inflow: { outflow_transaction: { entry: :account } },
                                                      transfer_as_outflow: { inflow_transaction: { entry: :account } } } ])
        .order(:date, :name, :id)
        .to_a

      @entries, foreign = candidates.partition { |entry| entry.currency == family.currency }
      @skipped_foreign_currency_count = foreign.size
    end

    def build_transactions
      exported_ids = @entries.map(&:id).to_set

      @entries.filter_map do |entry|
        transaction = entry.entryable
        transfer = transaction.transfer
        counterpart = counterpart_entry(entry, transfer)

        # A transfer between two exported accounts is booked once, from its
        # outflow leg; the inflow leg would repeat the same movement.
        next if counterpart && entry.amount.negative? && exported_ids.include?(counterpart.id)

        cents = (entry.amount * 100).round.to_i
        next if cents.zero?

        {
          type: transaction_type(entry, transfer),
          date: entry.date.strftime("%m/%d/%Y"),
          account: account_name(entry.account),
          account_type: ACCOUNT_TYPES.fetch(entry.account.accountable_type),
          split_account: counterpart ? account_name(counterpart.account) : category_name(transaction, cents),
          split_account_type: counterpart ? ACCOUNT_TYPES[counterpart.account.accountable_type] : nil,
          payee: transaction.merchant&.name,
          memo: entry.name,
          cents: cents
        }
      end
    end

    def counterpart_entry(entry, transfer)
      return unless transfer

      leg = transfer.inflow_transaction.entry.id == entry.id ? transfer.outflow_transaction : transfer.inflow_transaction
      leg.entry
    end

    # CHECK and DEPOSIT are the native bank types and CREDIT CARD the native
    # charge type; everything that has no native type (card payments and
    # refunds, transfers) is a general journal entry.
    def transaction_type(entry, transfer)
      return "GENERAL JOURNAL" if transfer

      case entry.account.accountable_type
      when "Depository" then entry.amount.positive? ? "CHECK" : "DEPOSIT"
      when "CreditCard" then entry.amount.positive? ? "CREDIT CARD" : "GENERAL JOURNAL"
      end
    end

    def category_name(transaction, cents)
      category = transaction.category
      return (cents.positive? ? UNCATEGORIZED_EXPENSE : UNCATEGORIZED_INCOME) unless category

      path = [ category.parent&.name, category.name ].compact.map { |part| clean(part).tr(":", "-") }
      path.join(":")
    end

    # Chart of accounts, parents before children. A category used only for
    # money coming in is income; any outflow makes it an expense.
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
          rows[path] = type if index == segments.size - 1 || !rows.key?(path)
        end
      end

      rows.sort_by { |name, _type| name }.map { |name, type| [ clean(name), type ] }
    end

    # The first field is the row keyword (or a "!" header keyword) and is
    # never user-supplied.
    # ":" separates parent and child accounts in IIF, so it cannot appear in a name.
    def account_name(account)
      clean(account.name).tr(":", "-")
    end

    def row(keyword, *fields)
      ([ keyword ] + fields.map { |field| clean(field) }).join("\t")
    end

    # IIF is tab-delimited with no escaping, so tabs and line breaks in
    # user-supplied names would corrupt the row; quotes and a leading "!"
    # change how QuickBooks reads a field.
    def clean(value)
      value.to_s.gsub(/[\t\r\n]+/, " ").tr('"', "'").strip.sub(/\A!+/, "")
    end

    def format_cents(cents)
      sign = cents.negative? ? "-" : ""
      "#{sign}#{cents.abs / 100}.#{(cents.abs % 100).to_s.rjust(2, '0')}"
    end
end
