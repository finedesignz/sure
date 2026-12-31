# What a user's accounts paid each merchant in one calendar year, to help
# prepare Forms 1099-NEC and 1099-MISC.
#
# Payments made by credit card are totalled apart: the card processor reports
# those on Form 1099-K, so they don't count toward the payer's threshold.
# https://www.irs.gov/pub/irs-prior/i1099mec--2026.pdf
class VendorPayments
  # Money that left for someone outside the family. Transfers, card payments,
  # loan payments and investment contributions move it between accounts.
  PAYMENT_KINDS = %w[standard one_time].freeze

  # The drill-down id of the payments that name no merchant.
  NO_VENDOR_ID = "none".freeze

  # Merchants are matched by name, so a bank's merchant and the family's own
  # merchant of the same name total as one payee. NULL when there is none.
  VENDOR_KEY_SQL = "lower(btrim(merchants.name))".freeze

  UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  Vendor = Data.define(:id, :name, :payments_count, :card_total, :other_total, :refunds_total, :unconverted_count) do
    def total
      card_total + other_total
    end

    def meets?(threshold)
      !threshold.nil? && id != VendorPayments::NO_VENDOR_ID && other_total >= threshold
    end
  end

  attr_reader :family, :user, :year

  # The reporting threshold, in US dollars, for payments made in +year+. From
  # 2027 the IRS may adjust the 2026 figure for inflation.
  def self.threshold_for(year)
    year >= 2026 ? 2_000 : 600
  end

  def initialize(family, user:, year:)
    @family = family
    @user = user
    @year = year
  end

  def currency
    family.currency
  end

  # The threshold is a dollar figure, so a family reporting in another
  # currency gets none unless it names its own.
  def default_threshold
    self.class.threshold_for(year) if currency == "USD"
  end

  def years
    first = Entry.where(account_id: account_ids, entryable_type: "Transaction").minimum(:date)&.year
    ([ first || Date.current.year, year ].min..Date.current.year).to_a.reverse
  end

  # Merchants that were paid this year, largest amount not paid by card first.
  def vendors
    @vendors ||= grouped_vendors.reject { |vendor| vendor.id == NO_VENDOR_ID }
      .sort_by { |vendor| [ -vendor.other_total, -vendor.total, vendor.name.downcase ] }
  end

  # Payments that name no merchant, totalled, or nil when every one does.
  def unassigned
    grouped_vendors.find { |vendor| vendor.id == NO_VENDOR_ID }
  end

  # The merchant +id+ stands for, as it appears on the accounts counted here
  # in any year, so that changing year keeps the same payee. Nil when the id
  # is not one of theirs.
  def vendor_name(id)
    return unless id.to_s.match?(UUID_FORMAT)

    Merchant.where(id: Transaction.joins(:entry)
              .where(merchant_id: id, entries: { account_id: account_ids })
              .select(:merchant_id))
      .pick(:name)
  end

  # The entries behind one row of the report, newest first, each with its
  # amount in the family currency as +converted_amount+ (nil without a rate).
  # A merchant's money back is listed with its payments, in a year it was paid.
  def payments(id)
    scope = if id == NO_VENDOR_ID
      entries.where("merchants.id IS NULL AND entries.amount > 0")
    else
      merchant_entries = entries.where("#{VENDOR_KEY_SQL} = lower(btrim(?))", vendor_name(id))
      merchant_entries.where("entries.amount > 0").exists? ? merchant_entries : merchant_entries.none
    end

    scope.select("entries.*", "#{converted_sql} AS converted_amount")
      .includes(:account, entryable: [ :category, :merchant ])
      .order(date: :desc, created_at: :desc, id: :desc)
  end

  private
    def account_ids
      @account_ids ||= family.income_statement(user: user).eligible_accounts.pluck(:id)
    end

    def entries
      Entry.where(entryable_type: "Transaction", account_id: account_ids, excluded: false,
                  date: Date.new(year, 1, 1)..Date.new(year, 12, 31))
        .excluding_pending
        .excluding_scheduled
        .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
        .joins("INNER JOIN accounts ON accounts.id = entries.account_id")
        .joins("LEFT JOIN merchants ON merchants.id = transactions.merchant_id")
        .where(transactions: { kind: PAYMENT_KINDS })
        .where("transactions.investment_activity_label IS NULL OR transactions.investment_activity_label NOT IN (?)",
               Transaction::INTERNAL_MOVEMENT_LABELS)
    end

    # Each amount at its own day's rate, NULL when there is none, so a sum
    # leaves it out rather than counting it at parity. Rounded one by one, so
    # a total is the sum of the rows its drill-down shows and is compared with
    # the threshold as it reads.
    def converted_sql
      rate = ExchangeRate.rate_sql(from: "entries.currency", to: Entry.connection.quote(currency), on: "entries.date")
      "ROUND(entries.amount * #{rate}, #{Money::Currency.new(currency).default_precision.to_i})"
    end

    def grouped_vendors
      @grouped_vendors ||= begin
        paid = "entries.amount > 0"
        card = "accounts.accountable_type = 'CreditCard'"

        rows = entries.group(Arel.sql(VENDOR_KEY_SQL)).pluck(*[
          VENDOR_KEY_SQL,
          "MIN(merchants.id::text)",
          "MIN(merchants.name)",
          # The parts of a split payment count as the one payment they were.
          "COUNT(DISTINCT COALESCE(entries.parent_entry_id, entries.id)) FILTER (WHERE #{paid})",
          "COALESCE(SUM(#{converted_sql}) FILTER (WHERE #{paid} AND #{card}), 0)",
          "COALESCE(SUM(#{converted_sql}) FILTER (WHERE #{paid} AND NOT #{card}), 0)",
          "COALESCE(-SUM(#{converted_sql}) FILTER (WHERE entries.amount < 0), 0)",
          "COUNT(*) FILTER (WHERE #{paid} AND #{converted_sql} IS NULL)",
          "COUNT(*) FILTER (WHERE entries.amount < 0 AND #{converted_sql} IS NULL)"
        ].map { |sql| Arel.sql(sql) })

        rows.filter_map do |key, id, name, count, card_total, other_total, refunds_total, unrated_paid, unrated_back|
          # A merchant that only paid money in was not a vendor.
          next if count.zero?

          Vendor.new(
            id: key.nil? ? NO_VENDOR_ID : id,
            name: name,
            payments_count: count,
            card_total: card_total.to_d,
            other_total: other_total.to_d,
            # Money in with no merchant is mostly income, not money back.
            refunds_total: key.nil? ? 0.to_d : refunds_total.to_d,
            unconverted_count: unrated_paid + (key.nil? ? 0 : unrated_back)
          )
        end
      end
    end
end
