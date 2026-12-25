# What contribution limits depend on about a person.
module User::ContributionProfile
  extend ActiveSupport::Concern

  def contribution_profile
    stored = preferences.to_h["contribution_profile"].to_h
    { birth_year: stored["birth_year"], hsa_coverage: stored["hsa_coverage"] }
  end

  def update_contribution_profile(birth_year:, hsa_coverage:)
    year = Integer(birth_year.to_s, 10, exception: false)
    return false if birth_year.present? && !year&.between?(1900, Date.current.year)
    return false unless Contribution::Limits::HSA_COVERAGES.include?(hsa_coverage)

    with_locked_preferences do |preferences|
      preferences["contribution_profile"] = { "birth_year" => year, "hsa_coverage" => hsa_coverage }
    end
    true
  end
end
