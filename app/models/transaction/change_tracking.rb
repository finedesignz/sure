# The category, merchant and kind live on the transaction, so a change to them
# does not show up as an entry change.
module Transaction::ChangeTracking
  extend ActiveSupport::Concern

  included do
    after_update :log_transaction_edited,
                 if: -> { saved_change_to_category_id? || saved_change_to_merchant_id? || saved_change_to_kind? }
  end

  private
    def log_transaction_edited
      return unless entry

      # A nested save writes the transaction before its entry, so the stored
      # date can still be the one the change started from.
      LedgerChange.capture(entry, action: "edited", previous_date: entry.date_in_database) do
        field_changes = {}
        field_changes["category"] = names_for(Category, saved_change_to_category_id) if saved_change_to_category_id?
        field_changes["merchant"] = names_for(Merchant, saved_change_to_merchant_id) if saved_change_to_merchant_id?
        field_changes["kind"] = saved_change_to_kind if saved_change_to_kind?
        field_changes
      end
    end

    def names_for(model, ids)
      names = model.where(id: ids.compact).pluck(:id, :name).to_h
      ids.map { |id| names[id] }
    end
end
