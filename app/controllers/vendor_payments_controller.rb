class VendorPaymentsController < ApplicationController
  # Plain digits only: an exponent such as 1e1000000 would take minutes to format.
  THRESHOLD_FORMAT = /\A\d{1,10}(?:\.(\d+))?\z/

  before_action :set_report

  def index
    respond_to do |format|
      format.html do
        @breadcrumbs = breadcrumbs_to([ t("vendor_payments.index.title"), nil ])
      end
      format.csv do
        send_csv export.summary(threshold: @threshold), "vendor_payments_#{@report.year}.csv"
      end
    end
  end

  def show
    @vendor_id = params[:id]
    @vendor_name = @vendor_id == VendorPayments::NO_VENDOR_ID ? t("vendor_payments.no_vendor") : @report.vendor_name(@vendor_id)
    raise ActiveRecord::RecordNotFound unless @vendor_name

    scope = @report.payments(@vendor_id)

    respond_to do |format|
      format.html do
        @pagy, @payments = pagy(scope, limit: safe_per_page(50), page: requested_page)
        @breadcrumbs = breadcrumbs_to(
          [ t("vendor_payments.index.title"), vendor_payments_path(year: @report.year, threshold: @threshold_param) ],
          [ @vendor_name, nil ]
        )
      end
      format.csv do
        send_csv export.payments(scope), "vendor_payments_#{@report.year}_#{@vendor_name.parameterize.presence || "vendor"}.csv"
      end
    end
  end

  private
    def set_report
      @report = VendorPayments.new(Current.family, user: Current.user, year: requested_year)
      # Links and the form repeat this, never the raw parameter.
      @threshold_param = requested_threshold_param
      @threshold = @threshold_param ? BigDecimal(@threshold_param) : @report.default_threshold
    end

    # Early in the year the forms being prepared are last year's.
    def requested_year
      year = params[:year].to_s.to_i
      return year if year.between?(1900, Date.current.year)

      Date.current.month <= 3 ? Date.current.year - 1 : Date.current.year
    end

    # The parameter as typed, when it is an amount to no more decimal places
    # than the currency has.
    def requested_threshold_param
      value = params[:threshold]
      return unless value.is_a?(String) && value.valid_encoding?

      match = THRESHOLD_FORMAT.match(value)
      value if match && match[1].to_s.length <= Money::Currency.new(@report.currency).default_precision
    end

    def requested_page
      params[:page].to_s.to_i.clamp(1, 1_000_000)
    end

    def export
      VendorPayments::CsvExport.new(@report)
    end

    def send_csv(data, filename)
      send_data data, filename: filename, type: "text/csv"
    end

    def breadcrumbs_to(*crumbs)
      [ [ t("breadcrumbs.home"), root_path ], [ t("breadcrumbs.reports"), reports_path ], *crumbs ]
    end
end
