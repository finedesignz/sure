# Contributions to the US tax-advantaged accounts a user can see, for one tax
# year, by account owner and limit group. Money into such an account counts when
# it is labeled a contribution or transferred in from an ordinary account; a
# user can correct any of it with a designation (Transaction#contribution).
class Contribution::Tracker
  # Cash that lands in an investment account without being contributed.
  OTHER_ACTIVITY = [ "Buy", "Sell", "Sweep In", "Sweep Out", "Dividend", "Reinvestment", "Interest", "Fee", "Exchange" ].freeze

  Row = Data.define(:entry, :counted, :tax_year, :tax_years, :source)

  Summary = Data.define(:owner, :group, :limit, :employee, :employer, :total_limit, :rows) do
    # Employer HSA money uses up the person's own limit; other employer money
    # only counts toward the plan's combined ceiling.
    def used
      group == "hsa" ? employee + employer : employee
    end

    def remaining
      limit - used
    end

    def combined
      employee + employer
    end
  end

  attr_reader :year

  def initialize(user:, year:)
    @user = user
    @year = year
  end

  def summaries
    accounts.group_by { [ _1.owner, group_of(_1) ] }
            .map { |(owner, group), group_accounts| summarize(owner, group, group_accounts) }
            .sort_by { [ _1.owner&.display_name.to_s, Contribution::Limits.groups.index(_1.group) ] }
  end

  def accounts?
    accounts.any?
  end

  # Entries the user may designate: inflows into a tracked account.
  def candidate(entry_id)
    Entry.where(account_id: accounts.map(&:id), entryable_type: "Transaction")
         .where("entries.amount < 0")
         .find(entry_id)
  end

  # The tax years an entry may count for.
  def self.tax_years_for(entry)
    group = Contribution::Limits.group_for(entry.account.accountable.subtype)
    years = [ entry.date.year ]
    years.unshift(entry.date.year - 1) if Contribution::Limits.prior_year_window?(group) && entry.date <= Date.new(entry.date.year, 4, 15)
    years
  end

  private
    def accounts
      @accounts ||= @user.accessible_accounts.visible
                         .where(accountable_type: %w[Investment Depository], currency: "USD")
                         .includes(:accountable, :owner)
                         .select { group_of(_1) }
    end

    def group_of(account)
      Contribution::Limits.group_for(account.accountable.subtype)
    end

    def summarize(owner, group, group_accounts)
      rows = rows_for(group, group_accounts)
      counted = rows.select { _1.counted && _1.tax_year == year }
      amounts = ->(source) { counted.select { _1.source == source }.sum(BigDecimal("0")) { -_1.entry.amount } }

      Summary.new(
        owner: owner,
        group: group,
        limit: Contribution::Limits.limit(year:, group:, **(owner&.contribution_profile || {})),
        employee: amounts.call("employee"),
        employer: amounts.call("employer"),
        total_limit: Contribution::Limits.total_limit(year:, group:),
        rows: rows
      )
    end

    def rows_for(group, group_accounts)
      last_date = Contribution::Limits.prior_year_window?(group) ? Date.new(year + 1, 4, 15) : Date.new(year, 12, 31)

      entries = Entry.where(account_id: group_accounts.map(&:id), entryable_type: "Transaction", excluded: false)
                     .where("entries.amount < 0")
                     .where(date: Date.new(year, 1, 1)..last_date)
                     .includes(:account, entryable: { transfer_as_inflow: { outflow_transaction: { entry: { account: :accountable } } } })
                     .order(date: :desc, id: :desc)

      entries.filter_map { row_for(_1) }
    end

    def row_for(entry)
      transaction = entry.entryable
      return if transaction.pending? || OTHER_ACTIVITY.include?(transaction.investment_activity_label)

      designation = transaction.contribution
      tax_years = self.class.tax_years_for(entry)
      tax_year = designation["tax_year"]

      Row.new(
        entry: entry,
        counted: designation.fetch("counted") { contributed?(transaction) },
        tax_year: tax_years.include?(tax_year) ? tax_year : entry.date.year,
        tax_years: tax_years,
        source: designation["source"] || "employee"
      )
    end

    # A transfer from another tax-advantaged account is a rollover.
    def contributed?(transaction)
      source = transaction.transfer_as_inflow&.outflow_transaction&.entry&.account
      return false if source && group_of(source)

      source.present? || transaction.investment_activity_label == "Contribution"
    end
end
