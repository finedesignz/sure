# The sync history a member sees for a QuickBooks connection.
class QuickbooksLog < ApplicationRecord
  KEEP_FOR = 180.days
  EVENTS = %w[connected disconnected sent rejected retry_scheduled retried needs_attention account_problem relinked unlinked settled sync_failed].freeze

  belongs_to :quickbooks_item
  belongs_to :posting, class_name: "QuickbooksPosting", foreign_key: :quickbooks_posting_id, optional: true

  enum :level, { info: "info", warn: "warn", error: "error" }, default: :info

  validates :event, inclusion: { in: EVENTS }

  scope :recent, -> { order(created_at: :desc, id: :desc) }
  scope :expired, -> { where(created_at: ...KEEP_FOR.ago) }
end
