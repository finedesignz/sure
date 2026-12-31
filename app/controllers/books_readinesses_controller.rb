class BooksReadinessesController < ApplicationController
  before_action :require_preview_features!

  def show
    period = BooksReadiness.period_from(params)
    return redirect_to(books_readiness_path, alert: t(".invalid_range")) unless period

    @start_date, @end_date = period.values_at(:start_date, :end_date)
    @readiness = BooksReadiness.new(Current.family, user: Current.user, **period)
  end
end
