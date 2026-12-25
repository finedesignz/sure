module Entry::ChangeTracking
  extend ActiveSupport::Concern

  TRACKED_ATTRIBUTES = %w[date name amount currency excluded].freeze

  included do
    after_create :log_entry_added
    after_update :log_entry_edited
    after_destroy :log_entry_removed
  end

  private
    def log_entry_added
      LedgerChange.capture(self, action: "added")
    end

    def log_entry_edited
      field_changes = saved_changes.slice(*TRACKED_ATTRIBUTES)
      return if field_changes.empty? && !saved_change_to_account_id?

      LedgerChange.capture(self, action: "edited", previous_date: date_before_last_save) do
        next field_changes unless saved_change_to_account_id?

        names = Account.where(id: saved_change_to_account_id).pluck(:id, :name).to_h
        field_changes.merge("account" => saved_change_to_account_id.map { |id| names[id] })
      end
    end

    # Entries removed along with their whole account take their history with
    # them, so there is nothing to record.
    def log_entry_removed
      return if destroyed_by_association&.active_record == Account

      LedgerChange.capture(self, action: "removed")
    end
end
