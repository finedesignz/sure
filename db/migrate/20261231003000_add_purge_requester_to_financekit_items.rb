class AddPurgeRequesterToFinancekitItems < ActiveRecord::Migration[8.1]
  # Who asked for the discard, so the recovery sweep can name them in the
  # change history when it finishes a purge the job did not.
  def change
    add_column :financekit_items, :purge_requested_by, :jsonb
  end
end
