# The QuickBooks Desktop side of a connection: the login the Web Connector signs
# in with, and which company file the connection belongs to.
module QuickbooksItem::DesktopConnectable
  extend ActiveSupport::Concern

  included do
    prepend SameFile
    validate :company_was_reviewed, on: :update, if: -> { desktop? && sending_enabled_changed?(to: true) }
    validates :home_currency, inclusion: { in: ->(_) { Money::Currency.as_options.map(&:iso_code) } },
      if: -> { desktop? && home_currency_changed? && !home_currency_from_company? && home_currency.present? }
    has_one :web_connector_session, class_name: "QuickbooksWebConnectorSession", dependent: :delete
  end

  LOGIN = %w[web_connector_username web_connector_password_digest web_connector_file_id web_connector_seen_at].freeze

  # Desktop knows a company by its name, which can change for one connection
  # before another hears of it. Its file tells as well. Too wide a match does no
  # harm: what was sent is compared by entry.
  module SameFile
    private
      def same_company_items
        return super unless desktop? && company_file.present?

        super.or(QuickbooksItem.desktop.where("LOWER(REPLACE(BTRIM(company_file), '/', '\\')) = ?", self.class.normalize_company_file(company_file)))
      end
  end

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

    # Windows ignores case, and takes either slash.
    def normalize_company_file(path)
      path.to_s.strip.tr("/", "\\").downcase
    end
  end

  # QuickBooks names the home currency only for a company with several. For any
  # other, Sure takes the family's, and the member can correct it.
  def currency_correctable?
    desktop? && company_key.present? && !home_currency_from_company?
  end

  def web_connector_password?(password)
    ActiveSupport::SecurityUtils.secure_compare(web_connector_password_digest.to_s, self.class.digest_web_connector_secret(password))
  end

  # Connects, or connects again after a disconnect, under a new password.
  #
  # The connection counts as connected from here on, before the Web Connector
  # first calls: the member has to choose accounts and check names first, and the
  # page offers that only for a connected company. A run under the old password ends.
  #
  # @return [String] the password, which is not stored
  def connect_web_connector!
    password = SecureRandom.base58(32)

    transaction do
      lock! if persisted?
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
    # Whoever signed in with the old password did so before the lock, so its run
    # is here to be ended.
    reload_web_connector_session&.finish!
    chart.prepare!

    password
  end

  # What an open company file has in common with this connection. A name alone says
  # little, a file can be moved or copied, and a copy keeps the stamp.
  #
  # @param stamps [Array<String>] the web_connector_file_ids the file carries
  # @return [Array<Symbol>] of :name, :path and :stamp
  def company_matches(name:, path:, stamps:)
    { name: company_key.present? && self.class.normalize_company_name(name) == company_key,
      path: company_file.present? && self.class.normalize_company_file(path) == self.class.normalize_company_file(company_file),
      stamp: web_connector_file_id.present? && stamps.include?(web_connector_file_id) }.select { |_, same| same }.keys
  end

  # Whether the open file is surely the one this connection belongs to: in its
  # place, and with its name or its stamp.
  def same_company?(**open)
    matches = company_matches(**open)
    matches.include?(:path) && matches.size > 1
  end

  # Settles which connection may write to the open company, if any. The only way to
  # it, because a posting must never reach another company than the one it was made
  # for.
  #
  # @return [QuickbooksItem, nil] this connection, an earlier one that takes over
  #   from it, or nil when nothing may be sent
  def meet_company(name:, path:, stamps:)
    open = { name: name, path: path, stamps: stamps }
    return if path.blank?

    # Two connections could otherwise each find the company free.
    family.with_lock do
      if company_key
        same_company?(**open) && rename_company(name) ? self : note_other_company(name: name, path: path)
      else
        bind_company(open)
      end
    end
  end

  # The member says that the company file found elsewhere is this one, moved. Sure
  # can't tell that from a copy.
  #
  # @param path [String] the file the member was shown
  # @return [Boolean] false when another was found since, or belongs to another connection
  def confirm_company_moved!(path)
    family.with_lock do
      reload
      open = { name: pending_company_name, path: pending_company_file, stamps: [] }
      next false if pending_company_file.blank? || path != pending_company_file || other_connections_of(open).any?

      update!(name: pending_company_name, company_key: self.class.normalize_company_name(pending_company_name),
              company_file: pending_company_file, pending_company_name: nil, pending_company_file: nil)
      true
    end
  end

  # The family's other connections with anything in common with a company file.
  def other_connections_of(open)
    family.quickbooks_items.desktop.where.not(id: id).select { |item| item.company_matches(**open).any? }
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
    return if last&.event == "sync_failed" && last.message == message

    log!("sync_failed", level: "error", message: message)
    report_web_connector_problem(message)
  end

  def report_web_connector_problem(message)
    DebugLogEntry.capture(
      category: "provider_sync_error", level: "error", source: self.class.name, provider_key: "quickbooks",
      family: family, message: message, metadata: { quickbooks_item_id: id }
    )
  end

  private
    # The first run says which company it is, and the page then which currency Sure
    # takes it to use. Only after that is there something to switch on.
    def company_was_reviewed
      errors.add(:base, I18n.t("quickbooks_desktop.problems.not_met")) if company_key.nil?
    end

    # Only a company that no other connection knows is new. One that is surely known
    # keeps its old connection, which knows what was sent: it takes over the login of
    # this one, which never sent anything. Anything in between is for the member.
    def bind_company(open)
      others = other_connections_of(open)
      earlier = others.first
      return if others.many? || (earlier && !(earlier.same_company?(**open) && earlier.free_for?(user)))

      transaction do
        earlier&.take_over_login!(self)
        (earlier || self).tap { |item| item.update!(name: open[:name], company_key: self.class.normalize_company_name(open[:name]), company_file: open[:path]) }
      end
    end

    # @return [Boolean] false when the new name is another connection's
    def rename_company(name)
      key = self.class.normalize_company_name(name)
      return false if family.quickbooks_items.desktop.where(company_key: key).where.not(id: id).exists?

      update!(name: name, company_key: key, pending_company_name: nil, pending_company_file: nil)
    end

    def note_other_company(name:, path:)
      update!(pending_company_name: name, pending_company_file: path)
      nil
    end
end
