# What contribution limits depend on about a person.
module User::ContributionProfile
  extend ActiveSupport::Concern

  # HSA coverage can differ from year to year. A year with none of its own
  # takes the latest earlier one.
  def contribution_profile(tax_year)
    stored = preferences.to_h["contribution_profile"].to_h
    coverages = stored["hsa_coverage"].to_h
    latest = coverages.keys.select { _1.to_i <= tax_year }.max

    { birth_year: stored["birth_year"], hsa_coverage: latest && coverages[latest] }
  end

  def update_contribution_profile(birth_year:, hsa_coverage:, tax_year:)
    year = Integer(birth_year.to_s, 10, exception: false)
    return false if birth_year.present? && !year&.between?(1900, Date.current.year)
    return false unless Contribution::Limits::HSA_COVERAGES.include?(hsa_coverage)

    with_locked_preferences do |preferences|
      coverages = preferences.dig("contribution_profile", "hsa_coverage").to_h
      preferences["contribution_profile"] = { "birth_year" => year, "hsa_coverage" => coverages.merge(tax_year.to_s => hsa_coverage) }
    end
    true
  end
end
