module CdsHelper
  def cd_time_left(depository)
    days = depository.days_to_maturity

    if days.nil?
      t("cds.time_left.no_date")
    elsif days.positive?
      t("cds.time_left.days", count: days)
    elsif days.zero?
      t("cds.time_left.today")
    else
      t("cds.time_left.matured", count: -days)
    end
  end

  def cd_maturity_decision_options
    Depository::MATURITY_DECISIONS.map { |decision| [ t("cds.decisions.#{decision}"), decision ] }
  end
end
