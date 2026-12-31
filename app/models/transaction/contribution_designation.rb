# How a user says an inflow counts toward contribution limits.
module Transaction::ContributionDesignation
  extend ActiveSupport::Concern

  SOURCES = %w[employee employer].freeze

  def contribution
    extra.is_a?(Hash) && extra["contribution"].is_a?(Hash) ? extra["contribution"] : {}
  end

  def designate_contribution!(counted:, tax_year:, source:)
    raise ArgumentError, "unknown source" unless SOURCES.include?(source)

    # Locked so a concurrent sync writing other keys of extra is not undone.
    with_lock do
      update!(extra: (extra || {}).merge("contribution" => { "counted" => counted, "tax_year" => tax_year, "source" => source }))
    end
  end
end
