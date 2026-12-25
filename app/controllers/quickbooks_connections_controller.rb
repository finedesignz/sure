class QuickbooksConnectionsController < ApplicationController
  include SafeProviderRedirect

  layout "settings"

  TRUSTED_HOSTS = %w[intuit.com].freeze
  OAUTH_STATE_KEY = :quickbooks_oauth_state
  RECENT_SYNCS = 10
  LISTED_POSTINGS = 50

  before_action :require_admin!
  before_action :require_preview_features!
  before_action :set_connection

  def show
    return unless @connection.persisted?

    @syncs = @connection.syncs.ordered.limit(RECENT_SYNCS)
    @posted_count = @connection.postings.posted.count
    @postings = listed_postings
    # Before the first run, what it would send.
    @preview = Quickbooks::Ledger.new(@connection) if @syncs.empty? && own_connection? && @connection.ready?
  end

  def update
    return redirect_to(quickbooks_connection_path, alert: t(".connect_first")) unless @connection.persisted? && own_connection?

    if @connection.update_setup(setup_params)
      redirect_to quickbooks_connection_path, notice: t(".success")
    else
      redirect_to quickbooks_connection_path, alert: @connection.errors.full_messages.to_sentence
    end
  end

  # Sends the user to Intuit to pick a company and allow access.
  def connect
    return redirect_to(quickbooks_connection_path, alert: t(".not_configured")) unless Provider::QuickbooksOnline.configured?
    return redirect_to(quickbooks_connection_path, alert: t(".already_connected")) if @connection.connected?

    state = SecureRandom.urlsafe_base64(32)
    session[OAUTH_STATE_KEY] = state
    safe_redirect_to_provider(
      @connection.provider.authorization_url(redirect_uri: callback_quickbooks_connection_url, state: state),
      trusted_hosts: TRUSTED_HOSTS,
      fallback_path: quickbooks_connection_path,
      fallback_alert: t(".not_configured"),
      status: :see_other
    )
  end

  def callback
    state = session.delete(OAUTH_STATE_KEY)
    valid = state.present? && ActiveSupport::SecurityUtils.secure_compare(state, params[:state].to_s)
    unless valid && params[:code].present? && params[:realmId].to_s.match?(/\A\d+\z/)
      return redirect_to(quickbooks_connection_path, alert: t(".not_authorized"))
    end

    @connection.complete_authorization!(user: Current.user, code: params[:code].to_s, realm_id: params[:realmId], redirect_uri: callback_quickbooks_connection_url)
    redirect_to quickbooks_connection_path, notice: t(".success")
  rescue QuickbooksConnection::DifferentCompany
    redirect_to quickbooks_connection_path, alert: t(".different_company", company: @connection.company_name || @connection.realm_id)
  rescue QuickbooksConnection::CompanyTaken
    redirect_to quickbooks_connection_path, alert: t(".company_taken")
  rescue QuickbooksConnection::NotReady => e
    redirect_to quickbooks_connection_path, alert: e.message
  rescue Provider::QuickbooksOnline::Error => e
    DebugLogEntry.capture(
      category: "quickbooks_sync", level: "warn", message: "QuickBooks could not be connected: #{e.message}",
      source: self.class.name, provider_key: "quickbooks", family: Current.family, metadata: { kind: e.kind, status: e.status, code: e.code }
    )
    redirect_to quickbooks_connection_path, alert: t(".failed")
  end

  def sync
    return redirect_to(quickbooks_connection_path, alert: t(".not_ready")) unless @connection.persisted? && @connection.ready?

    @connection.sync_later
    redirect_to quickbooks_connection_path, notice: t(".started")
  end

  # The user corrected in QuickBooks what changed in Sure after it was sent.
  def corrected
    @connection.postings_visible_to(Current.user).changed_since.find(params[:posting_id]).corrected!
    redirect_to quickbooks_connection_path, notice: t(".success"), status: :see_other
  end

  # Drops the access, not the record of what was sent.
  def destroy
    @connection.disconnect! if @connection.persisted?
    redirect_to quickbooks_connection_path, notice: t(".success"), status: :see_other
  end

  private
    def set_connection
      @connection = QuickbooksConnection.for(Current.family)
    end

    # What is sent follows the access of the admin who connected, so only they
    # choose it. Any admin can see the state, send and disconnect.
    def own_connection?
      @connection.user == Current.user
    end
    helper_method :own_connection?

    def listed_postings
      visible = @connection.postings_visible_to(Current.user)
      {
        failed: visible.failed.order(date: :desc),
        changed: visible.changed_since.order(date: :desc),
        sent: visible.posted.where(changed_at: nil).order(posted_at: :desc)
      }.transform_values { |scope| scope.limit(LISTED_POSTINGS).to_a }
    end

    def setup_params
      params.require(:quickbooks_connection).permit(:start_on, :send_uncategorized, account_ids: [], remote_ids: {})
    end
end
