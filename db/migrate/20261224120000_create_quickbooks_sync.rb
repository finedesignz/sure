class CreateQuickbooksSync < ActiveRecord::Migration[8.1]
  def change
    create_table :quickbooks_connections, id: :uuid do |t|
      t.references :family, null: false, foreign_key: { on_delete: :cascade }, type: :uuid, index: false
      # Whose view of the books is sent: the accounts this member can open.
      # Without a member nothing is sent, but the record of postings stays.
      t.references :user, foreign_key: { on_delete: :nullify }, type: :uuid, index: false
      t.string :status, null: false, default: "disconnected"
      t.string :environment, null: false
      t.string :realm_id
      t.string :company_name
      t.text :access_token
      t.text :refresh_token
      t.datetime :access_token_expires_at
      t.date :start_on
      t.uuid :account_ids, array: true, null: false, default: []
      t.boolean :multicurrency, null: false, default: false
      t.boolean :send_uncategorized, null: false, default: false
      t.jsonb :remote_accounts, null: false, default: []
      t.timestamps
    end
    # One set of books; a sandbox company and a real one are kept apart.
    add_index :quickbooks_connections, [ :family_id, :environment ], unique: true
    add_index :quickbooks_connections, :user_id
    add_index :quickbooks_connections, [ :environment, :realm_id ], unique: true, where: "realm_id IS NOT NULL"

    create_table :quickbooks_ledger_accounts, id: :uuid do |t|
      t.references :quickbooks_connection, null: false, foreign_key: { on_delete: :cascade }, type: :uuid, index: false
      # "account:<id>", "category:<id>" or a synthetic name such as "transfers".
      t.string :source_key, null: false
      t.string :remote_id, null: false
      t.string :remote_name, null: false
      t.timestamps
      t.index [ :quickbooks_connection_id, :source_key ], unique: true, name: "index_quickbooks_ledger_accounts_on_source"
    end

    create_table :quickbooks_postings, id: :uuid do |t|
      t.references :quickbooks_connection, null: false, foreign_key: { on_delete: :cascade }, type: :uuid, index: false
      # Plain ids, kept after the entry is deleted: they are the record of what
      # QuickBooks already has.
      t.uuid :entry_id, null: false
      t.uuid :account_id, null: false
      # The money it covers, one per Sure entry: [{ entry_id, parent_id, date, cents }]
      t.jsonb :legs, null: false, default: []
      t.string :status, null: false
      # Sent with every attempt; QuickBooks answers a repeat with the first result.
      t.uuid :request_id, null: false
      t.string :resource, null: false
      t.string :kind, null: false
      t.jsonb :payload, null: false, default: {}
      t.string :digest, null: false
      t.string :description
      t.date :date, null: false
      t.decimal :amount, precision: 19, scale: 4, null: false
      t.string :remote_id
      t.integer :attempts, null: false, default: 0
      t.text :error
      t.datetime :posted_at
      # What Sure makes of the entry now, when that is no longer what was sent,
      # and the state the user said they corrected in QuickBooks.
      t.datetime :changed_at
      t.string :current_digest
      t.string :corrected_digest
      t.timestamps
      t.index [ :quickbooks_connection_id, :entry_id ], unique: true, name: "index_quickbooks_postings_on_entry"
      t.index [ :quickbooks_connection_id, :status ], name: "index_quickbooks_postings_on_status"
    end
  end
end
