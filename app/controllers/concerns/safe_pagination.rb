# frozen_string_literal: true

module SafePagination
  extend ActiveSupport::Concern

  MAX_PAGE = 1_000_000

  included do
    helper_method :carried_page_params if respond_to?(:helper_method)
  end

  private
    # The page parameters safe to put in a link, a redirect or the session. A
    # hand-edited hash cannot go in a URL, and a NUL byte cannot be stored.
    def carried_page_params
      { page: params[:page], per_page: params[:per_page] }.transform_values { |value| value.to_s[/\A[1-9]\d{0,6}\z/] }
    end

    # The filter group of a list page. A hand-edited URL can send text where the
    # group belongs, or a NUL byte, which the database rejects.
    def search_param_group
      group = params[:q]
      return ActionController::Parameters.new unless group.is_a?(ActionController::Parameters)

      ActionController::Parameters.new(without_nul_bytes(group.to_unsafe_h))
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
      allowed_values = [ 10, 20, 30, 50, 100 ]
      # The default can be a page size remembered from an earlier request.
      default = default.to_s.to_i
      default = 10 unless allowed_values.include?(default)

      per_page = params[:per_page].to_s.to_i

      return default if per_page <= 0

      allowed_values.include?(per_page) ? per_page : allowed_values.min_by { |v| (v - per_page).abs }
    end
end
