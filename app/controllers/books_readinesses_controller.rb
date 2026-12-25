class BooksReadinessesController < ApplicationController
  # Years outside this are typing mistakes, and the database rejects the far ones.
  READABLE_YEARS = 1900..2999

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
      return unless params[key].is_a?(String)

      date = Date.iso8601(params[key])
      date if READABLE_YEARS.cover?(date.year)
    rescue ArgumentError # Date::Error, or a string too long to parse
      nil
    end
end
