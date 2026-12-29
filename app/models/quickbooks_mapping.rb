# Which QuickBooks account a Sure account or category posts to.
#
# The name is stored rather than recomputed, so renaming something in Sure never
# starts a second account in QuickBooks. `remote_id` is QuickBooks' own id, known
# once the edition has found or created the account.
class QuickbooksMapping < ApplicationRecord
  UNCATEGORIZED_EXPENSE = "uncategorized:expense".freeze
  UNCATEGORIZED_INCOME = "uncategorized:income".freeze
  TRANSFER_CLEARING = "transfers".freeze

  belongs_to :quickbooks_item

  enum :kind, {
    bank: "bank", credit_card: "credit_card", expense: "expense", income: "income", clearing: "clearing"
  }, validate: true

  scope :enabled, -> { where(enabled: true) }
  scope :accounts, -> { where(kind: %w[bank credit_card]) }
  scope :categories, -> { where.not(kind: %w[bank credit_card]) }
  scope :ordered, -> { order(Arel.sql("LOWER(remote_name)"), :id) }

  normalizes :remote_name, with: ->(name) { clean_path(name) }

  before_validation -> { self.remote_name = quickbooks_item.clean_account_name(remote_name) }, if: -> { remote_name_changed? && quickbooks_item }

  validates :key, presence: true, uniqueness: { scope: :quickbooks_item_id }
  validates :remote_name, presence: true
  validate :segments_fit_quickbooks, if: :remote_name_changed?

  before_update :forget_account, if: -> { remote_name_changed? && !remote_id_changed? }

  class << self
    def key_for(record)
      "#{record.class.name.underscore}:#{record.id}"
    end

    # QuickBooks separates a parent from its sub-account with a colon and
    # refuses quotes, tabs and line breaks in a name.
    def clean_segment(name)
      name.to_s.gsub(/[[:cntrl:]]+/, " ").tr('"', "'").tr(":", "-").squish
    end

    def clean_path(name)
      name.to_s.split(":").map { |segment| clean_segment(segment) }.reject(&:blank?).join(":")
    end
  end

  def record_id
    key.split(":", 2).last
  end

  private
    # Written even where this copy holds nothing: a sync may have saved an id
    # for the old name since it was read.
    def forget_account
      remote_id_will_change!
      self.remote_id = self.problem = self.recheck_at = nil
    end

    def segments_fit_quickbooks
      return if remote_name.blank? || quickbooks_item.nil?

      limit = quickbooks_item.name_limit
      errors.add(:remote_name, :too_long, count: limit) if remote_name.split(":").any? { |segment| segment.length > limit }
    end
end
