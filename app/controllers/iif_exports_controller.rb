class IifExportsController < ApplicationController
  def show
    start_date = parse_date(:start_date) || Date.current.beginning_of_year
    end_date = parse_date(:end_date) || Date.current

    return head :unprocessable_entity if end_date < start_date

    export = IifExport.new(
      Current.family,
      user: Current.user,
      start_date: start_date,
      end_date: end_date,
      account_ids: Array(params[:account_ids]).presence
    )

    response.headers["X-Skipped-Foreign-Currency"] = export.skipped_foreign_currency_count.to_s
    send_data export.to_iif, filename: export.filename, type: "text/plain; charset=utf-8"
  end

  private
    def parse_date(key)
      Date.iso8601(params[key].to_s) if params[key].present?
    rescue Date::Error
      nil
    end
end
