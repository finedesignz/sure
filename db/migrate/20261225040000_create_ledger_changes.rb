class CreateLedgerChanges < ActiveRecord::Migration[8.1]
  def change
    add_column :families, :books_closed_on, :date

    create_table :ledger_changes, id: :uuid do |t|
      # Kept on the row so history stays with the family that made it, even if
      # the account later moves to another one.
      t.references :family, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :account, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      # No foreign key: the history of a deleted entry has to outlive it.
      t.uuid :entry_id, null: false
      t.references :user, type: :uuid, foreign_key: { on_delete: :nullify }
      t.references :impersonator, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }
      # Names as they were, so removing a user doesn't erase who made a change.
      t.string :user_name
      t.string :impersonator_name
      t.string :action, null: false
      t.string :entry_type, null: false
      t.date :entry_date, null: false
      t.string :entry_name
      t.decimal :amount, precision: 19, scale: 4, null: false
      t.string :currency, null: false
      t.jsonb :field_changes, null: false, default: {}
      # The closing date in force, set only when the change touched a closed period.
      t.date :closed_through
      t.datetime :created_at, null: false
    end

    add_index :ledger_changes, [ :account_id, :created_at ]
    add_index :ledger_changes, [ :account_id, :created_at ],
              where: "closed_through IS NOT NULL", name: "index_ledger_changes_after_close"
    add_index :ledger_changes, :entry_id
    add_check_constraint :ledger_changes, "action IN ('added', 'edited', 'removed')",
                         name: "chk_ledger_changes_action"
  end
end
