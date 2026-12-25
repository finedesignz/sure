# A family's link to one QuickBooks Online company. Sending is one-way: Sure
# posts its transactions and never changes or deletes anything in QuickBooks.
#
# `user` is the admin who connected it, and whose access decides what is sent.
# Any admin of the family can see the connection and end it. Once ended, whoever
# connects again takes it over.
#
# Disconnecting drops the tokens but keeps the row and its postings. They are
# the only record of what the company already has, so a later reconnect goes on
# from there instead of posting everything again.
class QuickbooksConnection < ApplicationRecord
  include Syncable, Encryptable

  ACCOUNTABLE_TYPES = %w[Depository CreditCard].freeze
  TOKEN_REFRESH_BUFFER = 2.minutes

  NotReady = Class.new(StandardError)
  # Consent was given for another company than the one these postings are in.
  DifferentCompany = Class.new(StandardError)
  CompanyTaken = Class.new(StandardError)

  enum :status, { disconnected: "disconnected", connected: "connected", requires_update: "requires_update" }

  if encryption_ready?
    encrypts :access_token
    encrypts :refresh_token
  end

  belongs_to :family
  belongs_to :user, optional: true

  has_many :ledger_accounts, class_name: "QuickbooksLedgerAccount", dependent: :delete_all
  has_many :postings, class_name: "QuickbooksPosting", dependent: :delete_all

  validates :environment, inclusion: { in: Provider::QuickbooksOnline::BASE_URLS.keys }
  validates :family_id, uniqueness: { scope: :environment }
  validate :user_belongs_to_family

  def self.for(family)
    family.quickbooks_connections.find_or_initialize_by(environment: Provider::QuickbooksOnline.config.environment)
  end

  # The nightly run. It goes on with what an admin started, never first.
  def self.send_all_later
    connected.where(id: Sync.where(syncable_type: name).select(:syncable_id)).includes(:user).find_each do |connection|
      connection.sync_later if connection.ready?
    end
  end

  # Everything a sync needs: consent, a member still allowed to give it, a
  # first day and at least one account.
  def ready?
    connected? && sender_allowed? && start_on.present? && sent_accounts.exists?
  end

  def sender_allowed?
    user.present? && user.active? && user.admin? && user.preview_features_enabled?
  end

  def sandbox?
    environment == "sandbox"
  end

  # The accounts that can be sent: cash and cards the member can open.
  def selectable_accounts
    family.accounts.accessible_by(user).historical.where(accountable_type: ACCOUNTABLE_TYPES, currency: family.currency)
  end

  # Of those, the ones chosen. Read through the member's current access, so
  # losing access to an account stops it being sent.
  def sent_accounts
    selectable_accounts.where(id: account_ids)
  end

  # What the setup page saves: the first day, the accounts, and which existing
  # QuickBooks account stands for each (`remote_ids`: source key => id).
  # A choice of account counts for what is sent from now on.
  def update_setup(attributes)
    remote_ids = attributes.delete(:remote_ids).to_h
    attributes[:account_ids] = selectable_accounts.where(id: attributes[:account_ids]).pluck(:id) if attributes.key?(:account_ids)

    errors.clear
    transaction do
      assign_attributes(attributes)
      errors.add(:start_on, :blank) if start_on.blank?
      errors.add(:start_on, I18n.t("quickbooks_connections.errors.start_on_moved_back")) if start_on && start_on_was && start_on < start_on_was && postings.posted.exists?
      raise ActiveRecord::Rollback if errors.any?

      save!
      remote_ids.each { |source_key, remote_id| map_account(source_key, remote_id) }
      true
    end || false
  end

  # Source keys of what the setup page offers to map: sendable accounts, and
  # the family's categories.
  def mappable
    selectable_accounts.alphabetically.map { |account| [ "account:#{account.id}", account.name, Quickbooks::Chart.fitting_types(account.accountable_type) ] } +
      family.categories.includes(:parent).alphabetically_by_hierarchy.map { |category| [ "category:#{category.id}", category.name_with_parent, Quickbooks::Chart::PROFIT_AND_LOSS_TYPES ] }
  end

  # Postings a member may read about: those of accounts they can open.
  def postings_visible_to(viewer)
    postings.where(account_id: family.accounts.accessible_by(viewer).select(:id))
  end

  # Ends the sign-in at Intuit for `user`. Nothing is stored until QuickBooks
  # has shown, with the new tokens, that they open this very company and that
  # it fits. Another company than before is fine while nothing was sent.
  def complete_authorization!(user:, code:, realm_id:, redirect_uri:)
    raise DifferentCompany if self.realm_id.present? && self.realm_id != realm_id && postings.exists?

    tokens = provider.exchange_code(code: code, redirect_uri: redirect_uri)
    raise Provider::QuickbooksOnline::Error.new("QuickBooks returned no refresh token", :unavailable) if tokens[:refresh_token].blank?

    begin
      company = company_attributes(tokens[:access_token], realm_id)
      raise CompanyTaken if self.class.where.not(id: id).exists?(environment: environment, realm_id: realm_id)

      transaction do
        ledger_accounts.delete_all if persisted? && self.realm_id != realm_id
        self.account_ids = [] if self.user != user
        store_tokens!(tokens, user: user, realm_id: realm_id, status: :connected, **company)
      end
    rescue StandardError
      revoke(tokens[:refresh_token])
      raise
    end
  rescue ActiveRecord::RecordNotUnique
    raise CompanyTaken
  end

  # The company's name and chart, for the setup page and for matching.
  def refresh_company!
    update!(with_access_token { |token| company_attributes(token, realm_id) })
  end

  # Yields a valid access token, once more with a new one if it is refused.
  def with_access_token
    token = fresh_access_token
    begin
      yield token
    rescue Provider::QuickbooksOnline::Error => e
      raise unless e.kind == :unauthorized
      yield fresh_access_token(rejected: token)
    end
  rescue Provider::QuickbooksOnline::Error => e
    update!(status: :requires_update) if e.kind.in?(%i[unauthorized invalid_grant])
    raise
  end

  # Refreshed under the row lock when about to expire, or when `rejected` was
  # just refused: Intuit can rotate the refresh token, so two refreshes at once
  # could leave the connection with a dead one. with_lock reloads the row, so
  # tokens another process stored are used as they are.
  def fresh_access_token(rejected: nil)
    with_lock do
      raise NotReady, I18n.t("quickbooks_connections.errors.not_connected") if refresh_token.blank?

      expiring = access_token.blank? || access_token_expires_at.nil? || access_token_expires_at <= TOKEN_REFRESH_BUFFER.from_now
      store_tokens!(provider.refresh_access_token(refresh_token)) if expiring || (rejected && access_token == rejected)
      access_token
    end
  end

  def disconnect!
    revoke(refresh_token) if refresh_token.present?
    update!(access_token: nil, refresh_token: nil, access_token_expires_at: nil, status: :disconnected)
  end

  def provider
    @provider ||= Provider::QuickbooksOnline.from_config(environment: environment)
  end

  private
    # Raises when the company keeps its books in another currency.
    def company_attributes(token, realm_id)
      currencies = provider.preferences(token, realm_id).fetch("CurrencyPrefs", {})
      home_currency = currencies.dig("HomeCurrency", "value")
      if home_currency.present? && home_currency != family.currency
        raise NotReady, I18n.t("quickbooks_connections.errors.currency", company: home_currency, family: family.currency)
      end

      {
        multicurrency: currencies["MultiCurrencyEnabled"] == true,
        company_name: provider.company_info(token, realm_id)["CompanyName"],
        remote_accounts: provider.accounts(token, realm_id).map { |account| account.slice("Id", "Name", "FullyQualifiedName", "AccountType") }
      }
    end

    # Best effort: a token Intuit was not told about lapses by itself.
    def revoke(token)
      provider&.revoke(token)
    rescue Provider::QuickbooksOnline::Error => e
      DebugLogEntry.capture(
        category: "quickbooks_sync", level: "warn", message: "QuickBooks access could not be revoked: #{e.message}",
        source: self.class.name, provider_key: "quickbooks", family: family, metadata: { quickbooks_connection_id: id }
      )
    end

    def map_account(source_key, remote_id)
      _, _, fitting = @mappable_by_key&.fetch(source_key, nil) || (@mappable_by_key = mappable.index_by(&:first))[source_key]
      return unless fitting
      return ledger_accounts.where(source_key: source_key).delete_all if remote_id.blank?

      remote = remote_accounts.find { |account| account["Id"] == remote_id && fitting.include?(account["AccountType"]) }
      return unless remote

      ledger_accounts.find_or_initialize_by(source_key: source_key).update!(remote_id: remote["Id"], remote_name: remote["FullyQualifiedName"] || remote["Name"])
    end

    def store_tokens!(tokens, **attributes)
      update!(
        access_token: tokens[:access_token],
        refresh_token: tokens[:refresh_token] || refresh_token,
        access_token_expires_at: tokens[:expires_in].seconds.from_now,
        **attributes
      )
    end

    def user_belongs_to_family
      errors.add(:user, :invalid) if user && user.family_id != family_id
    end
end
