# Append-only history of changes to ledger entries. Signed-in users' changes are
# always recorded; unattended ones (bank syncs, jobs) only when they touch a
# period on or before the family's closing date.
class LedgerChange < ApplicationRecord
  belongs_to :account
  belongs_to :user, optional: true
  belongs_to :impersonator, class_name: "User", optional: true

  enum :action, { added: "added", edited: "edited", removed: "removed" }, validate: true

  scope :after_close, -> { where.not(closed_through: nil) }
  scope :visible_to, ->(user) { where(account_id: user.accessible_accounts.select(:id)) }

  # A valuation is a balance, not money moving, so it keeps its stored sign.
  def display_amount(value = amount)
    money = Money.new(value, currency)
    entry_type == "Valuation" ? money : -money
  end

  # A persisted row is never edited or deleted through the app. Rows leave only
  # with their account, through the database cascade.
  def readonly?
    persisted?
  end

  class << self
    # The block returns the field changes. It only runs when the change is going
    # to be recorded, so unattended writes don't pay for looking up names.
    def capture(entry, action:, previous_date: nil)
      attributes = attributes_for(entry, action:, previous_date:)
      return unless attributes

      attributes[:field_changes] = yield if block_given?
      create!(attributes)
    end

    # For Transaction.reassign_category!, which writes with update_all and so
    # never reaches the model callbacks.
    def capture_recategorization(previous_category_ids, category_id)
      return if previous_category_ids.empty?

      names = Category.where(id: previous_category_ids.values.push(category_id).compact.uniq).pluck(:id, :name).to_h

      Entry.where(entryable_type: "Transaction", entryable_id: previous_category_ids.keys)
           .includes(account: :family)
           .find_in_batches do |entries|
        rows = entries.filter_map do |entry|
          previous_id = previous_category_ids[entry.entryable_id]
          next if previous_id == category_id

          attributes = attributes_for(entry, action: "edited")
          attributes&.merge(field_changes: { "category" => [ names[previous_id], names[category_id] ] })
        end

        insert_all!(rows) if rows.any?
      end
    end

    # For the stale pending cleanup, which excludes with update_all.
    def capture_exclusions(entry_ids)
      rows = Entry.where(id: entry_ids).includes(account: :family).filter_map do |entry|
        attributes_for(entry, action: "edited")&.merge(field_changes: { "excluded" => [ false, true ] })
      end

      insert_all!(rows) if rows.any?
    end

    private
      def attributes_for(entry, action:, previous_date: nil)
        closed_on = entry.account.family.books_closed_on
        closed = closed_on.present? && [ previous_date, entry.date ].compact.min <= closed_on
        return unless Current.user || closed

        impersonator = Current.true_user unless Current.true_user == Current.user

        {
          account_id: entry.account_id,
          entry_id: entry.id,
          user_id: Current.user&.id,
          impersonator_id: impersonator&.id,
          action: action,
          entry_type: entry.entryable_type,
          entry_date: entry.date,
          entry_name: entry.name,
          amount: entry.amount,
          currency: entry.currency,
          field_changes: {},
          closed_through: (closed_on if closed)
        }
      end
  end
end
