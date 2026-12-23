require "csv"

# Monthly balance sheet for a family, one row per month: the balance of every
# account group, the asset and liability totals and net worth. It reads the
# same series the Reports net worth chart draws, so the file matches the screen.
class BalanceSheetExport
  XLSX_CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze
  CSV_CONTENT_TYPE = "text/csv".freeze

  Column = Struct.new(:key, :label, :kind, keyword_init: true)

  # A monthly series is built for the whole range, so an open-ended request
  # would otherwise cost seconds per century.
  MAX_YEARS = 10
  MAX_FUTURE_YEARS = 1

  attr_reader :family, :period

  def initialize(family, user:, period:)
    @family = family
    @user = user
    @period = bounded(period)
  end

  def filename(extension)
    "balances_#{period.start_date.strftime('%Y%m%d')}_to_#{period.end_date.strftime('%Y%m%d')}.#{extension}"
  end

  # Header labels, then one array per month. Amounts are plain decimals with
  # two places and no currency symbol, so a spreadsheet reads them as numbers.
  def to_csv
    CSV.generate(force_quotes: true) do |csv|
      csv << header_row
      rows.each do |row|
        csv << [ row[:date].iso8601, *row[:cells].map { |amount| fixed_point(amount) } ]
      end
    end
  end

  def to_xlsx
    Xlsx.new(
      sheet_name: I18n.t("balance_sheet_exports.sheet_name"),
      header: header_row,
      rows: rows.map { |row| [ row[:date], *row[:cells] ] }
    ).to_binary
  end

  def header_row
    [ I18n.t("balance_sheet_exports.columns.date"), *columns.map(&:label) ]
  end

  # Each group is rounded to cents once; the totals, net worth and change are
  # derived from those rounded cells, so every row foots to the cent.
  def rows
    @rows ||= begin
      previous_net_worth = nil

      points.map do |point|
        groups = point[:groups].index_by { |group| [ group[:classification], group[:name] ] }
        group_amount = ->(classification, name) { groups.fetch([ classification, name ])[:value].amount.round(2) }

        assets = asset_group_names.sum { |name| group_amount.call("asset", name) }
        liabilities = liability_group_names.sum { |name| group_amount.call("liability", name) }
        net_worth = assets - liabilities
        change = previous_net_worth ? net_worth - previous_net_worth : 0.to_d
        previous_net_worth = net_worth

        cells = columns.map do |column|
          case column.kind
          when :asset_group then group_amount.call("asset", column.key)
          when :liability_group then group_amount.call("liability", column.key)
          when :assets then assets
          when :liabilities then liabilities
          when :net_worth then net_worth
          when :change then change
          end
        end

        { date: point[:date], cells: cells }
      end
    end
  end

  def columns
    @columns ||= begin
      [
        *asset_group_names.map { |name| Column.new(key: name, label: name, kind: :asset_group) },
        Column.new(key: :assets, label: I18n.t("balance_sheet_exports.columns.total_assets"), kind: :assets),
        *liability_group_names.map { |name| Column.new(key: name, label: name, kind: :liability_group) },
        Column.new(key: :liabilities, label: I18n.t("balance_sheet_exports.columns.total_liabilities"), kind: :liabilities),
        Column.new(key: :net_worth, label: I18n.t("balance_sheet_exports.columns.net_worth"), kind: :net_worth),
        Column.new(key: :change, label: I18n.t("balance_sheet_exports.columns.change"), kind: :change)
      ]
    end
  end

  private
    attr_reader :user

    # A fixed two-place string from the BigDecimal itself; `format("%.2f")`
    # would go through Float and lose cents on very large balances.
    def fixed_point(amount)
      rounded = amount.to_d.round(2)
      rounded = 0.to_d if rounded.zero? # never print "-0.00"
      whole, fraction = rounded.to_s("F").split(".")
      "#{whole}.#{fraction.to_s.ljust(2, "0")}"
    end

    def points
      @points ||= BalanceSheet::NetWorthBreakdownSeriesBuilder
        .new(family, user: user)
        .breakdown_series(period: period)[:values]
    end

    def bounded(period)
      latest = Date.current + MAX_FUTURE_YEARS.years
      end_date = [ period.end_date, latest ].min
      start_date = [ [ period.start_date, end_date - MAX_YEARS.years ].max, end_date ].min

      return period if start_date == period.start_date && end_date == period.end_date

      Period.custom(start_date: start_date, end_date: end_date)
    end

    # Every point carries the same groups, so the first one names the columns.
    def asset_group_names
      group_names("asset")
    end

    def liability_group_names
      group_names("liability")
    end

    def group_names(classification)
      groups = points.first&.dig(:groups) || []
      groups.select { |group| group[:classification] == classification }.map { |group| group[:name] }
    end
end
