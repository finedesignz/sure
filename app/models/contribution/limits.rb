# The limits in config/contribution_limits.yml.
module Contribution::Limits
  HSA_COVERAGES = %w[self_only family].freeze
  CATCH_UP_AGE = 50
  HSA_CATCH_UP_AGE = 55
  HIGHER_CATCH_UP_AGES = (60..63)

  class << self
    def years
      data.fetch("years").keys.sort
    end

    def groups
      data.fetch("groups").keys
    end

    def subtypes
      data.fetch("groups").values.flat_map { _1["subtypes"] }
    end

    def group_for(subtype)
      data.fetch("groups").find { |_, group| group["subtypes"].include?(subtype) }&.first
    end

    # IRA and HSA contributions made by the tax deadline can count for the year before.
    def prior_year_window?(group)
      data.dig("groups", group, "prior_year_window") == true
    end

    # The last day a contribution can count for +year+: April 15 of the next
    # year, or the next business day, as listed with the year's limits.
    def prior_year_deadline(year)
      date = data.dig("years", year, "prior_year_deadline")

      date ? Date.iso8601(date) : Date.new(year + 1, 4, 15)
    end

    def sources(year)
      data.dig("years", year, "sources")
    end

    # The person's own limit, with the catch-up for the age they reach in the
    # year. An unknown birth year gets no catch-up.
    def limit(year:, group:, birth_year: nil, hsa_coverage: nil)
      row = data.dig("years", year, group)
      base = group == "hsa" ? row.fetch(hsa_coverage.presence || "self_only") : row.fetch("limit")

      base + catch_up(row, group, birth_year && year - birth_year)
    end

    # The combined employee and employer ceiling, where the plan has one.
    # Catch-up deferrals come on top of it.
    def total_limit(year:, group:, birth_year: nil)
      row = data.dig("years", year, group)
      row["total"] && row["total"] + catch_up(row, group, birth_year && year - birth_year)
    end

    private
      def catch_up(row, group, age)
        return 0 unless age
        return (age >= HSA_CATCH_UP_AGE ? row.fetch("catch_up") : 0) if group == "hsa"
        return row["catch_up_60_63"] if row["catch_up_60_63"] && HIGHER_CATCH_UP_AGES.cover?(age)

        age >= CATCH_UP_AGE ? row.fetch("catch_up") : 0
      end

      def data
        @data ||= YAML.safe_load_file(Rails.root.join("config/contribution_limits.yml"))
      end
  end
end
