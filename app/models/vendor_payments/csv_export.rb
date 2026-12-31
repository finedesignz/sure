require "csv"

# The vendor payment report and its drill-down as CSV. Amounts are plain
# numbers so a spreadsheet can add them; names are escaped against formulas.
class VendorPayments::CsvExport
  def initialize(report)
    @report = report
  end

  # One row per vendor, then the payments that name none.
  def summary(threshold:)
    header = headers(:year, :vendor, :payments, :paid_by_card, :paid_other, :total,
                     :money_back, :currency, :threshold, :meets_threshold, :unconverted)

    rows = [ *report.vendors, report.unassigned ].compact.map do |vendor|
      [
        report.year,
        vendor.name || I18n.t("vendor_payments.no_vendor"),
        vendor.payments_count,
        number(vendor.card_total),
        number(vendor.other_total),
        number(vendor.total),
        number(vendor.refunds_total),
        report.currency,
        (number(threshold) if threshold),
        (yes_no(vendor.meets?(threshold)) if threshold),
        vendor.unconverted_count
      ]
    end

    generate(header, rows)
  end

  def payments(entries)
    header = headers(:date, :description, :vendor, :account, :category, :paid_by_card,
                     :amount, :currency, :converted_amount, :missing_rate)

    rows = entries.map do |entry|
      [
        entry.date.iso8601,
        entry.name,
        entry.entryable.merchant&.name,
        entry.account.name,
        entry.entryable.category&.name,
        yes_no(entry.account.accountable_type == "CreditCard"),
        number(entry.amount, entry.currency),
        entry.currency,
        (number(entry["converted_amount"]) if entry["converted_amount"]),
        yes_no(!entry["converted_amount"])
      ]
    end

    generate(header, rows)
  end

  private
    attr_reader :report

    def headers(*keys)
      keys.map { |key| I18n.t("vendor_payments.csv.#{key}", currency: report.currency) }
    end

    def yes_no(value)
      I18n.t("vendor_payments.csv.#{value ? "affirmative" : "negative"}")
    end

    def number(amount, currency = report.currency)
      precision = Money::Currency.new(currency).default_precision
      rounded = amount.to_d.round(precision)
      # Rounding to no places gives an Integer, which has no decimal form to ask for.
      precision.zero? ? rounded.to_s : rounded.to_s("F")
    end

    def generate(header, rows)
      CSV.generate do |csv|
        csv << header
        rows.each { |row| csv << CsvSanitizer.sanitize_row(row) }
      end
    end
end
