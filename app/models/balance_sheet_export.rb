require "csv"

# Monthly balance sheet for a family, one row per month: the balance of every
# account group, the asset and liability totals and net worth. It reads the
# same series the Reports net worth chart draws, so the file matches the screen.
class BalanceSheetExport
  XLSX_CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze
  CSV_CONTENT_TYPE = "text/csv".freeze

  Column = Struct.new(:key, :label, :kind, keyword_init: true)

  attr_reader :family, :period

  def initialize(family, user:, period:)
    @family = family
    @user = user
    @period = period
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
        csv << [ row[:date].iso8601, *row[:cells].map { |amount| format("%.2f", amount) } ]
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

  def rows
    @rows ||= points.map do |point|
      groups = point[:groups].index_by { |group| [ group[:classification], group[:name] ] }

      cells = columns.map do |column|
        case column.kind
        when :asset_group then groups.fetch([ "asset", column.key ])[:value].amount
        when :liability_group then groups.fetch([ "liability", column.key ])[:value].amount
        when :assets then point[:assets].amount
        when :liabilities then point[:liabilities].amount
        when :net_worth then point[:value].amount
        when :change then point[:trend].value.amount
        end
      end

      { date: point[:date], cells: cells }
    end
  end

  def columns
    @columns ||= begin
      asset_groups, liability_groups = group_labels

      [
        *asset_groups.map { |name| Column.new(key: name, label: name, kind: :asset_group) },
        Column.new(key: :assets, label: I18n.t("balance_sheet_exports.columns.total_assets"), kind: :assets),
        *liability_groups.map { |name| Column.new(key: name, label: name, kind: :liability_group) },
        Column.new(key: :liabilities, label: I18n.t("balance_sheet_exports.columns.total_liabilities"), kind: :liabilities),
        Column.new(key: :net_worth, label: I18n.t("balance_sheet_exports.columns.net_worth"), kind: :net_worth),
        Column.new(key: :change, label: I18n.t("balance_sheet_exports.columns.change"), kind: :change)
      ]
    end
  end

  private
    attr_reader :user

    def points
      @points ||= BalanceSheet::NetWorthBreakdownSeriesBuilder
        .new(family, user: user)
        .breakdown_series(period: period)[:values]
    end

    # Every point carries the same groups, so the first one names the columns.
    def group_labels
      groups = points.first&.dig(:groups) || []

      [ "asset", "liability" ].map do |classification|
        groups.select { |group| group[:classification] == classification }.map { |group| group[:name] }
      end
    end
end
