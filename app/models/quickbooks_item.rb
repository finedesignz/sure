# A one-way connection from Sure to one QuickBooks company. Sure posts
# transactions to it and never reads any back.
#
# Each edition moves postings its own way (Online calls Intuit's API, Desktop
# waits for the Web Connector to ask), but both take them from the same
# QuickbooksItem::Outbox, which owns what is sent, retried and recorded.
#
# Disconnecting keeps the row and its postings. They are the only record of what
# QuickBooks already holds, so deleting them would post everything again after a
# reconnect.
class QuickbooksItem < ApplicationRecord
  include Syncable, Encryptable
  include Online, DesktopConnectable

  if encryption_ready?
    encrypts :client_secret
    encrypts :access_token
    encrypts :refresh_token
  end

  ACCOUNT_TYPES = { "Depository" => "bank", "CreditCard" => "credit_card" }.freeze

  # Longest name QuickBooks accepts for one account, per edition. A parent and
  # its sub-account each get the full length.
  EDITION_NAME_LIMITS = { "online" => 100, "desktop" => 31 }.freeze

  # Editions Sure pushes to during a sync, and the class that does it. It answers
  # #deliver, taking postings from the outbox.
  COURIERS = { "online" => "QuickbooksItem::OnlineCourier" }.freeze

  # Editions a member can connect today.
  CONNECTABLE_EDITIONS = %w[online desktop].freeze

  enum :edition, { online: "online", desktop: "desktop" }, validate: true
  enum :status, { good: "good", requires_update: "requires_update" }, default: :good

  belongs_to :family
  belongs_to :user, optional: true

  has_many :mappings, class_name: "QuickbooksMapping", dependent: :delete_all
  has_many :posting_entries, class_name: "QuickbooksPostingEntry", dependent: :delete_all
  has_many :logs, class_name: "QuickbooksLog", dependent: :delete_all
  has_many :postings, class_name: "QuickbooksPosting", dependent: :delete_all

  validates :name, :start_date, presence: true
  validates :company_key, uniqueness: { scope: %i[family_id edition] }, allow_nil: true
  validate :user_belongs_to_family, if: -> { user_id_changed? && user }

  before_validation -> { self.start_date ||= Date.current }, on: :create

  scope :ordered, -> { order(created_at: :desc, id: :desc) }
  # Leaves out Online sign-ins that were started and never finished.
  scope :listed, -> { where.not(edition: "online", company_key: nil) }
  scope :connected, -> { where.not(connected_at: nil) }
  scope :syncable, -> { connected.good.where(user_id: User.where(active: true, role: %w[admin super_admin]).select(:id)) }

  def connected?
    connected_at.present?
  end

  def sending?
    # Without the preview the member has no page to stop it on.
    connected? && good? && sending_enabled? && sender&.preview_features_enabled? == true
  end

  def state
    return :disconnected unless connected?
    return :requires_update if requires_update?

    sending_enabled? ? :sending : :paused
  end

  # The Sure name behind a mapping, for the member reviewing it.
  def label_for(mapping)
    @mapped_names ||= selectable_accounts.pluck(:id, :name).to_h.merge(family.categories.pluck(:id, :name).to_h)
    @mapped_names[mapping.record_id] || mapping.remote_name
  end

  # The member the connection sends for, while they may still manage it.
  def sender
    user if user&.active? && user.admin? && user.family_id == family_id
  end

  def currency
    home_currency.presence || family.currency
  end

  def name_limit
    EDITION_NAME_LIMITS.fetch(edition)
  end

  # An account name as QuickBooks will hold it. Two names that differ only in what
  # an edition drops are one account there.
  def clean_account_name(name)
    name = QuickbooksItem::Desktop::Qbxml.text(name) if desktop?
    QuickbooksMapping.clean_path(name)
  end

  # Accounts that may be sent: the sender can open them, reports include them,
  # and they are a kind QuickBooks can hold a register for.
  def selectable_accounts
    return Account.none unless sender

    family.accounts.accessible_by(sender).historical.included_in_reports
      .where(accountable_type: ACCOUNT_TYPES.keys)
  end

  def enabled_account_ids
    ids = mappings.enabled.accounts.map(&:record_id)
    ids.empty? ? [] : selectable_accounts.where(id: ids).pluck(:id)
  end

  # Whether the member still sends every account the posting is about.
  def sends?(posting)
    (posting.posting_entries.pluck(:account_id) - enabled_account_ids).empty?
  end

  def chart
    ChartOfAccounts.new(self)
  end

  def planner(only: nil, replacing: nil)
    Planner.new(self, only: only, replacing: replacing)
  end

  def outbox
    Outbox.new(self)
  end

  def courier
    @courier ||= COURIERS[edition]&.constantize&.new(self)
  end

  # Saves the member's choices, and which accounts are sent.
  def update_settings(attributes, account_ids: nil)
    transaction do
      update!(attributes)
      choose_accounts(account_ids) unless account_ids.nil?
    end
    true
  rescue ActiveRecord::RecordInvalid
    false
  end

  # @param names [Hash] mapping id => QuickBooks account name
  def rename_mappings(names)
    transaction do
      mappings.find(names.keys).each { |mapping| mapping.update!(remote_name: names[mapping.id]) }
    end
    true
  rescue ActiveRecord::RecordInvalid => error
    errors.add(:base, error.message)
    false
  end

  # A claim another connection left this long without sending it was abandoned.
  ABANDONED_CLAIM_AFTER = 1.day

  # What was sent to this company through any connection. A member who moves to
  # another family takes theirs along, but not every account it sent for.
  def company_posting_entries
    return posting_entries if company_key.nil?

    # What QuickBooks refused elsewhere, it doesn't hold.
    elsewhere = QuickbooksPosting.where.not(status: "rejected")
      .where(quickbooks_item_id: same_company_items.select(:id))
      .where("quickbooks_postings.status = 'sent' OR quickbooks_postings.request_body IS NOT NULL OR quickbooks_postings.created_at > ?", ABANDONED_CLAIM_AFTER.ago)
    posting_entries.or(QuickbooksPostingEntry.where(quickbooks_posting_id: elsewhere.select(:id)))
  end

  # Gives accounts QuickBooks couldn't use another try once their time has come,
  # or right away when the member asks.
  def recheck_accounts!(now: false)
    held = mappings.where.not(problem: nil)
    held = held.where("recheck_at IS NULL OR recheck_at <= ?", Time.current) unless now
    held.update_all(problem: nil, recheck_at: nil, updated_at: Time.current)
  end

  # Hands the connection to another member once its own has left. They choose
  # afresh what is sent, and the record of what already was carries over.
  def adopt!(new_user)
    transaction do
      mappings.accounts.update_all(enabled: false, updated_at: Time.current)
      # These can quote the last member's names, and no posting says whose they are.
      logs.where(posting: nil).delete_all
      update!(user: new_user, sending_enabled: false, start_date: Date.current)
    end
  end

  # Follows its member to another family, as their accounts do. It stays behind
  # when that family has the company connected already.
  def move_to_family!(new_family)
    return if company_key && new_family.quickbooks_items.exists?(edition: edition, company_key: company_key)

    update!(family: new_family)
  end

  # Postings and logs the member may see: none that covers an account they can't
  # open. Of accounts that are gone, only what was sent for this member.
  def visible_postings
    closed = Account.where.not(id: sender ? family.accounts.accessible_by(sender).select(:id) : [])
    postings.where.not(id: posting_entries.where(account_id: closed.select(:id)).select(:quickbooks_posting_id))
      .where(<<~SQL.squish, user_id: user_id)
        quickbooks_postings.user_id = :user_id OR NOT EXISTS (
          SELECT 1 FROM quickbooks_posting_entries claim
          WHERE claim.quickbooks_posting_id = quickbooks_postings.id
            AND NOT EXISTS (SELECT 1 FROM accounts WHERE accounts.id = claim.account_id)
        )
      SQL
  end

  def visible_logs
    about_accounts = logs.where("quickbooks_logs.details ? 'mapping_key'")
    logs.where(posting: nil).where.not(id: about_accounts.select(:id))
      .or(about_accounts.where("quickbooks_logs.details ->> 'mapping_key' IN (?)", visible_mappings.select(:key)))
      .or(logs.where(posting: visible_postings))
  end

  def visible_mappings
    hidden = mappings.accounts.reject { |mapping| selectable_account_ids.include?(mapping.record_id) }
    mappings.where.not(id: hidden)
  end

  def disconnect!
    update!(connected_at: nil, sending_enabled: false, status: :good)
    revoke_online_authorization if online?
    web_connector_session&.finish!
    log!("disconnected")
  end

  def log!(event, posting: nil, level: "info", code: nil, message: nil, details: {})
    logs.create!(event: event, posting: posting, level: level, code: code, message: message, details: details)
  end

  private
    def same_company_items
      QuickbooksItem.where(edition: edition, company_key: company_key)
    end

    def selectable_account_ids
      @selectable_account_ids ||= selectable_accounts.pluck(:id).to_set
    end

    def choose_accounts(account_ids)
      chosen = selectable_accounts.where(id: account_ids.compact_blank).to_a
      mappings.accounts.where.not(key: chosen.map { |account| QuickbooksMapping.key_for(account) }).update_all(enabled: false, updated_at: Time.current)
      chosen.each { |account| chart.for_account(account).update!(enabled: true) }
    end

    def user_belongs_to_family
      errors.add(:user, :invalid) unless user.family_id == family_id
    end
end
