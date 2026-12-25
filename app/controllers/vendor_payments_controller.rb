class VendorPaymentsController < ApplicationController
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
        @pagy, @payments = pagy(scope, limit: safe_per_page(50))
        @breadcrumbs = breadcrumbs_to(
          [ t("vendor_payments.index.title"), vendor_payments_path(year: @report.year) ],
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
      @threshold = requested_threshold || @report.default_threshold
    end

    # Early in the year the forms being prepared are last year's.
    def requested_year
      year = params[:year].to_s.to_i
      return year if year.between?(1900, Date.current.year)

      Date.current.month <= 3 ? Date.current.year - 1 : Date.current.year
    end

    def requested_threshold
      value = BigDecimal(params[:threshold].to_s, exception: false)
      value if value && value.finite? && value.positive?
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
