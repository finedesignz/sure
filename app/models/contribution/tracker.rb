# Contributions to the US tax-advantaged accounts a user can see, for one tax
# year, by account owner and limit group. Money into such an account counts when
# it is labeled a contribution or transferred in from an ordinary account; a
# user can correct any of it with a designation (Transaction#contribution).
class Contribution::Tracker
  # Cash that lands in an investment account without being contributed.
  OTHER_ACTIVITY = [ "Buy", "Sell", "Sweep In", "Sweep Out", "Dividend", "Reinvestment", "Interest", "Fee", "Exchange" ].freeze

  # Names of money moved between retirement accounts rather than contributed.
  # "Rollover IRA" and "Rollover account" name an account, not a movement.
  ROLLOVER_NAME = /
    (?<![a-z])(
      roll(ed|ing)?[ _-]?over(?![ _-]?(ira|account))
      | roth([ _-]?(ira|401\(?k\)?|403\(?b\)?|457\(?b\)?|tsp))?[ _-]?conv
      | in[ _-]?plan[ _-](roth[ _-])?conv
      | conversion[ _-](to[ _-]roth|from)
      | recharacteri[sz]
      | trustee[ _-](to[ _-]trustee|transfer)
    )
  /ix

  EMPLOYER_NAME = /\b(employer|match(ing|ed)?)\b/i
  OWN_DEFERRAL_NAME = /\b(employee|deferral)\b/i

  Row = Data.define(:entry, :counted, :tax_year, :tax_years, :source)

  # 401(k), 403(b), TSP and SIMPLE deferrals share one per-person limit.
  SHARED_DEFERRAL_GROUPS = %w[workplace simple].freeze

  # Employer money uses up the person's own HSA and 457(b) limits, but not a
  # 401(k)-style or SIMPLE deferral limit. Employer money in an IRA is SEP or
  # SIMPLE money, which leaves the IRA limit alone.
  EMPLOYER_COUNTS_GROUPS = %w[hsa 457b].freeze

  Summary = Data.define(:owner, :group, :limit, :employee, :employer, :total_limit, :rows, :shared_limit, :deferred_elsewhere) do
    def used
      employer_counts? ? employee + employer : employee
    end

    def employer_counts?
      EMPLOYER_COUNTS_GROUPS.include?(group)
    end

    def remaining
      own = limit - used
      return own unless shared_limit

      [ own, shared_limit - used - deferred_elsewhere ].min
    end

    def shared?
      deferred_elsewhere.positive?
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
    summaries = accounts.group_by { [ _1.owner, group_of(_1) ] }
                        .map { |(owner, group), group_accounts| summarize(owner, group, group_accounts) }

    share_deferral_limit(summaries)
            .sort_by { [ _1.owner&.display_name.to_s, Contribution::Limits.groups.index(_1.group) ] }
  end

  def accounts?
    tracked_accounts.exists?
  end

  # Entries the user may designate: the ones this year's page lists.
  def candidate(entry_id)
    entry = inflows(accounts).find(entry_id)
    raise ActiveRecord::RecordNotFound unless window(group_of(entry.account)).cover?(entry.date) && row_for(entry)

    entry
  end

  # The tax years an entry may count for.
  def self.tax_years_for(entry)
    group = Contribution::Limits.group_for(entry.account.accountable.subtype)
    years = [ entry.date.year ]
    previous = entry.date.year - 1
    # Only a year with limits listed has a page to show the money on.
    years.unshift(previous) if Contribution::Limits.years.include?(previous) &&
                               Contribution::Limits.prior_year_window?(group) &&
                               entry.date <= Contribution::Limits.prior_year_deadline(previous)
    years
  end

  private
    def share_deferral_limit(summaries)
      deferrals = summaries.select { SHARED_DEFERRAL_GROUPS.include?(_1.group) }.group_by(&:owner)

      summaries.map do |summary|
        next summary unless SHARED_DEFERRAL_GROUPS.include?(summary.group)

        summary.with(
          shared_limit: Contribution::Limits.limit(year:, group: "workplace", **profile_for(summary.owner)),
          deferred_elsewhere: deferrals[summary.owner].sum(BigDecimal("0"), &:employee) - summary.employee
        )
      end
    end

    def profile_for(owner)
      owner&.contribution_profile(year) || {}
    end

    # Closed accounts stay: money put into them still used up the year's limit.
    def accounts
      @accounts ||= tracked_accounts.includes(:accountable, :owner).to_a
    end

    def tracked_accounts
      scope = @user.accessible_accounts.historical.where(currency: "USD")
      subtypes = Contribution::Limits.subtypes

      scope.where(accountable_type: "Investment", accountable_id: Investment.where(subtype: subtypes).select(:id))
           .or(scope.where(accountable_type: "Depository", accountable_id: Depository.where(subtype: subtypes).select(:id)))
    end

    # A scheduled deposit has not used any of the limit yet.
    def inflows(into)
      Entry.where(account_id: into.map(&:id), entryable_type: "Transaction", excluded: false, currency: "USD")
           .where("entries.amount < 0")
           .excluding_scheduled
    end

    # The dates this year's page lists money from.
    def window(group)
      last = Contribution::Limits.prior_year_window?(group) ? Contribution::Limits.prior_year_deadline(year) : Date.new(year, 12, 31)

      Date.new(year, 1, 1)..last
    end

    def group_of(account)
      Contribution::Limits.group_for(account.accountable.subtype)
    end

    def summarize(owner, group, group_accounts)
      profile = profile_for(owner)
      rows = rows_for(group, group_accounts)
      counted = rows.select { _1.counted && _1.tax_year == year }
      amounts = ->(source) { counted.select { _1.source == source }.sum(BigDecimal("0")) { -_1.entry.amount } }

      Summary.new(
        owner: owner,
        group: group,
        limit: Contribution::Limits.limit(year:, group:, **profile),
        employee: amounts.call("employee"),
        employer: amounts.call("employer"),
        total_limit: Contribution::Limits.total_limit(year:, group:, birth_year: profile[:birth_year]),
        rows: rows,
        shared_limit: nil,
        deferred_elsewhere: BigDecimal("0")
      )
    end

    def rows_for(group, group_accounts)
      entries = inflows(group_accounts)
                  .where(date: window(group))
                  .includes(:parent_entry, account: :accountable, entryable: { transfer_as_inflow: { outflow_transaction: { entry: { account: :accountable } } } })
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
        source: designation["source"] || default_source(entry)
      )
    end

    # Providers label an employer match a contribution too, so go by the name
    # until the user says otherwise.
    def default_source(entry)
      # Money moved from another account is the person's own, whatever its name.
      return "employee" if entry.entryable.transfer_as_inflow

      return "employer" if entry.name.to_s.match?(EMPLOYER_NAME)
      # A split line that names the person's own deferral stays theirs.
      return "employee" if entry.name.to_s.match?(OWN_DEFERRAL_NAME)

      named?(entry, EMPLOYER_NAME) ? "employer" : "employee"
    end

    # A transfer from another retirement account or HSA is a rollover.
    def contributed?(transaction)
      source = transaction.transfer_as_inflow&.outflow_transaction&.entry&.account
      return false if source && (group_of(source) || retirement?(source))

      # A rollover can pass through checking, so its name outranks a matched transfer.
      return false if named?(transaction.entry, ROLLOVER_NAME)

      source.present? || transaction.investment_activity_label == "Contribution"
    end

    # A split line usually drops the words that named the whole deposit.
    def named?(entry, pattern)
      [ entry, entry.parent_entry ].compact.any? { _1.name.to_s.match?(pattern) }
    end

    # Covers plans with no limit tracked here, such as a SEP IRA or a pension.
    def retirement?(account)
      account.accountable_type.in?(%w[Investment Crypto]) && account.accountable.tax_treatment.to_s.in?(%w[tax_deferred tax_exempt])
    end
end
