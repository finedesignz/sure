# frozen_string_literal: true

module SafePagination
  extend ActiveSupport::Concern

  MAX_PAGE = 1_000_000
  PER_PAGE_VALUES = [ 10, 20, 30, 50, 100 ].freeze

  included do
    helper_method :carried_page_params if respond_to?(:helper_method)
  end

  private
    # The page parameters safe to put in a link, a redirect or the session. A
    # hand-edited hash cannot go in a URL, and a NUL byte cannot be stored.
    def carried_page_params
      page, per_page = [ params[:page], params[:per_page] ].map { |value| value.to_s[/\A[1-9]\d{0,6}\z/] }

      { page: (page if page.to_i <= MAX_PAGE), per_page: (per_page if PER_PAGE_VALUES.include?(per_page.to_i)) }
    end

    # The filter group of a list page. A hand-edited URL can send text where the
    # group belongs, or a NUL byte or an impossible date, which the database
    # rejects.
    def search_param_group
      group = params[:q]
      return ActionController::Parameters.new unless group.is_a?(ActionController::Parameters)

      filters = without_nul_bytes(group.to_unsafe_h)

      ActionController::Parameters.new(filters.reject { |key, value| key.in?(%w[start_date end_date]) && !iso_date?(value) })
    end

    def iso_date?(value)
      value.to_s.match?(/\A[1-9]\d{3}-\d{2}-\d{2}\z/) && Date.valid_date?(*value.to_s.split("-").map(&:to_i))
    end

    def without_nul_bytes(value)
      case value
      when String then value.delete("\0")
      when Array then value.map { |item| without_nul_bytes(item) }
      when Hash then value.transform_values { |item| without_nul_bytes(item) }
      else value
      end
    end

    # Pagy raises on a page that is not a positive integer, which a hand-edited
    # URL can send. A page past the last one shows the last.
    def pagy_get_page(vars, force_integer: true)
      params[vars[:page_param] || Pagy::DEFAULT[:page_param]].to_s.to_i.clamp(1, MAX_PAGE)
    end

    def safe_per_page(default = 10)
      # The default can be a page size remembered from an earlier request.
      default = default.to_s.to_i
      default = 10 unless PER_PAGE_VALUES.include?(default)

      per_page = params[:per_page].to_s.to_i

      return default if per_page <= 0

      PER_PAGE_VALUES.include?(per_page) ? per_page : PER_PAGE_VALUES.min_by { |v| (v - per_page).abs }
    end
end
