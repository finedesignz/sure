# Append-only history of changes to ledger entries. Signed-in users' changes are
# always recorded; unattended ones (bank syncs, jobs) only when they touch a
# period on or before the family's closing date.
class LedgerChange < ApplicationRecord
  belongs_to :account
  belongs_to :user, optional: true
  belongs_to :impersonator, class_name: "User", optional: true

  BATCH_SIZE = 1_000
  private_constant :BATCH_SIZE

  enum :action, { added: "added", edited: "edited", removed: "removed" }, validate: true

  scope :after_close, -> { where.not(closed_through: nil) }
  scope :visible_to, ->(user) {
    where(family_id: user.family_id, account_id: user.accessible_accounts.select(:id))
  }

  # A valuation is a balance, not money moving, so it keeps its stored sign.
  def display_amount(value = amount, in_currency = currency)
    money = Money.new(value, in_currency)
    entry_type == "Valuation" ? money : -money
  end

  # A persisted row is never edited or deleted through the app. Rows leave only
  # with their account or family, through their destruction callbacks.
  def readonly?
    persisted?
  end

  class << self
    def impersonator_name(user)
      [ user.first_name, user.last_name ].compact.join(" ").strip.presence
    end

    # The block returns the field changes. It only runs when the change is going
    # to be recorded, so unattended writes don't pay for looking up names.
    def capture(entry, action:, previous_date: nil)
      closed_on = closing_dates([ entry ])[entry.account.family_id]
      attributes = attributes_for(entry, action:, previous_date:, closed_on:)
      return unless attributes

      attributes[:field_changes] = yield if block_given?
      # Handing over the loaded account spares a query per row.
      create!(attributes.except(:account_id).merge(account: entry.account))
    end

    # For writes that skip model callbacks (import!, update_all). The block
    # returns an entry's field changes, or nil to leave the entry out. Only the
    # entry's current date is compared with the closing date, so a bulk write
    # that changes dates has to use capture with previous_date instead.
    def capture_entries(entry_ids, action:)
      entry_ids.each_slice(BATCH_SIZE) do |ids|
        entries = Entry.where(id: ids).includes(:account).to_a
        closed_dates = closing_dates(entries)

        rows = entries.filter_map do |entry|
          closed_on = closed_dates[entry.account.family_id]
          next unless (attributes = attributes_for(entry, action:, closed_on:))

          field_changes = block_given? ? yield(entry) : {}
          attributes.merge(field_changes: field_changes) if field_changes
        end

        insert_all!(rows) if rows.any?
      end
    end

    # For Transaction.reassign_category!, keyed by transaction id.
    def capture_recategorization(previous_category_ids, category_id)
      return if previous_category_ids.empty?

      names = Category.where(id: previous_category_ids.values.push(category_id).compact.uniq).pluck(:id, :name).to_h
      entry_ids = Entry.where(entryable_type: "Transaction", entryable_id: previous_category_ids.keys).ids

      capture_entries(entry_ids, action: "edited") do |entry|
        previous_id = previous_category_ids[entry.entryable_id]
        { "category" => [ names[previous_id], names[category_id] ] } unless previous_id == category_id
      end
    end

    private
      # Read at write time: a sync can hold a family loaded before the books
      # were closed.
      def closing_dates(entries)
        Family.where(id: entries.map { _1.account.family_id }.uniq).pluck(:id, :books_closed_on).to_h
      end

      def attributes_for(entry, action:, closed_on:, previous_date: nil)
        # Old rows can lack a date or currency. They must stay editable.
        date = entry.date || entry.created_at.to_date
        closed = closed_on.present? && [ previous_date, date ].compact.min <= closed_on
        user, impersonator = LedgerAttributed.actors
        # Instance-wide work reaches other families, whose history must not
        # name a stranger.
        user = impersonator = nil unless user&.family_id == entry.account.family_id
        return unless user || closed

        {
          family_id: entry.account.family_id,
          account_id: entry.account_id,
          entry_id: entry.id,
          user_id: user&.id,
          user_name: user&.display_name,
          impersonator_id: impersonator&.id,
          impersonator_name: impersonator && self.impersonator_name(impersonator),
          action: action,
          entry_type: entry.entryable_type,
          entry_date: date,
          entry_name: entry.name,
          amount: entry.amount,
          currency: entry.currency || entry.account.currency,
          field_changes: {},
          closed_through: (closed_on if closed)
        }
      end
  end
end
