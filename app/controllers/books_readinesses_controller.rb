class BooksReadinessesController < ApplicationController
  def show
    @start_date = parse_date(:start_date) || Date.current.beginning_of_year
    @end_date = parse_date(:end_date) || Date.current

    if @end_date < @start_date
      redirect_to books_readiness_path, alert: t(".invalid_range")
      return
    end

    @readiness = BooksReadiness.new(
      Current.family,
      user: Current.user,
      start_date: @start_date,
      end_date: @end_date
    )
  end

  private
    def parse_date(key)
      Date.iso8601(params[key].to_s) if params[key].present?
    rescue Date::Error
      nil
    end
end
