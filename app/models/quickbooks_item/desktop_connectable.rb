# The QuickBooks Desktop side of a connection: the login the Web Connector signs
# in with, and which company file the connection belongs to.
module QuickbooksItem::DesktopConnectable
  extend ActiveSupport::Concern

  included do
    has_one :web_connector_session, class_name: "QuickbooksWebConnectorSession", dependent: :delete
  end

  LOGIN = %w[web_connector_username web_connector_password_digest web_connector_file_id web_connector_seen_at].freeze

  class_methods do
    # @return [QuickbooksItem, nil] the same nil for a wrong name and a wrong password
    def authenticate_web_connector(username, password)
      item = desktop.connected.find_by(web_connector_username: username) if username.present?
      expected = item&.web_connector_password_digest || digest_web_connector_secret(SecureRandom.hex)

      item if ActiveSupport::SecurityUtils.secure_compare(expected, digest_web_connector_secret(password))
    end

    # The secrets are random and long, so a plain digest can't be reversed.
    def digest_web_connector_secret(secret)
      Digest::SHA256.hexdigest(secret.to_s)
    end

    def normalize_company_name(name)
      name.to_s.squish.downcase
    end
  end

  # Connects, or connects again after a disconnect, under a new password.
  #
  # The connection counts as connected from here on, before the Web Connector
  # first calls: the member has to choose accounts and check names first, and the
  # page offers that only for a connected company.
  #
  # @return [String] the password, which is not stored
  def connect_web_connector!
    password = SecureRandom.base58(32)

    transaction do
      already_connected = connected?
      update!(
        web_connector_username: web_connector_username || "sure-#{SecureRandom.base58(20)}",
        web_connector_file_id: web_connector_file_id || "{#{SecureRandom.uuid.upcase}}",
        web_connector_password_digest: self.class.digest_web_connector_secret(password),
        connected_at: connected_at || Time.current,
        status: :good
      )
      log!("connected") unless already_connected
    end
    chart.prepare!

    password
  end

  # Whether an open company file is the one this connection was first used with.
  # A file can move and a company can be renamed, and a copy carries the stamp of
  # the original, so two of the three have to agree.
  #
  # @param stamped [Boolean] the file carries this connection's web_connector_file_id
  def recognizes_company?(name:, path:, stamped:)
    return true if company_key.nil?

    same_path = path.present? && path.casecmp?(company_file.to_s)
    [ self.class.normalize_company_name(name) == company_key, same_path, stamped ].count(true) >= 2
  end

  # Ties the connection to the open company. A company connected before keeps its
  # old connection, which knows what was sent: that one takes over the login, and
  # this one, which never sent anything, goes.
  #
  # @return [QuickbooksItem, nil] the connection to go on with, or nil when the
  #   company belongs to another one in use
  def bind_company(name:, path:)
    key = self.class.normalize_company_name(name)
    earlier = family.quickbooks_items.desktop.where(company_key: key).where.not(id: id).first
    return if earlier && !(company_key.nil? && earlier.free_for?(user))

    bound = earlier || self
    transaction do
      bound.take_over_login!(self) if earlier
      bound.update!(name: name, company_key: key, company_file: path.presence || company_file)
    end
    bound
  end

  # Whether a member who connects this company again gets this connection.
  def free_for?(member)
    sender.nil? || (sender == member && !connected?)
  end

  # Sending stays off until the member has looked at the settings.
  def take_over_login!(newer)
    login = newer.attributes.slice(*LOGIN)
    QuickbooksWebConnectorSession.where(quickbooks_item: self).delete_all
    QuickbooksWebConnectorSession.where(quickbooks_item: newer).update_all(quickbooks_item_id: id)
    newer.class.find(newer.id).destroy!

    adopt!(newer.user) unless sender == newer.user
    update!(**login, connected_at: Time.current, sending_enabled: false, status: :good)
    log!("connected")
    chart.prepare!
  end

  # The Web Connector asks many times a day, so a lasting problem is logged once.
  def log_web_connector_problem(message)
    last = logs.recent.first
    log!("sync_failed", level: "error", message: message) unless last&.event == "sync_failed" && last.message == message
  end
end
