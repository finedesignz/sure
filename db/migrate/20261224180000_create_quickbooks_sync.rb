class CreateQuickbooksSync < ActiveRecord::Migration[8.1]
  def change
    create_table :quickbooks_items, id: :uuid do |t|
      t.references :family, type: :uuid, null: false, foreign_key: true
      # The member whose account access decides what may be sent.
      t.references :user, type: :uuid, foreign_key: { on_delete: :nullify }
      t.string :edition, null: false
      t.string :name, null: false
      # Identifies the QuickBooks company, so reconnecting finds the same record of what was sent.
      t.string :company_key
      t.string :home_currency
      t.string :status, null: false, default: "good"
      t.date :start_date, null: false
      t.boolean :sending_enabled, null: false, default: false
      t.boolean :send_uncategorized, null: false, default: false
      t.datetime :connected_at
      t.datetime :follow_up_at, precision: 0
      t.timestamps

      t.index [ :family_id, :edition, :company_key ], unique: true, name: "index_quickbooks_items_on_company"
    end

    create_table :quickbooks_mappings, id: :uuid do |t|
      t.references :quickbooks_item, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :key, null: false
      t.string :kind, null: false
      t.string :remote_name, null: false
      t.string :remote_id
      t.boolean :enabled, null: false, default: true
      # Why QuickBooks can't use this account, until the next run checks again.
      t.text :problem
      t.datetime :recheck_at
      t.timestamps

      t.index [ :quickbooks_item_id, :key ], unique: true
    end

    create_table :quickbooks_postings, id: :uuid do |t|
      t.references :quickbooks_item, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      # The member it was sent for. No foreign key: it only decides who may see it.
      t.uuid :user_id
      t.string :kind, null: false
      t.string :status, null: false, default: "sending"
      t.date :date, null: false
      t.decimal :amount, precision: 19, scale: 4, null: false
      t.string :currency, null: false
      t.jsonb :document, null: false, default: {}
      t.string :request_id, null: false
      t.text :request_body
      t.integer :attempts, null: false, default: 0
      t.datetime :last_attempt_at
      t.datetime :next_attempt_at
      # After this, only the member may have an unanswered request repeated, by
      # clearing it for one more sending.
      t.datetime :repeat_until
      t.boolean :cleared_to_repeat, null: false, default: false
      t.string :error_code
      t.text :error_message
      t.string :remote_type
      t.string :remote_id
      t.datetime :sent_at
      t.timestamps

      t.index [ :quickbooks_item_id, :status, :created_at ]
      t.index :request_id, unique: true
    end

    # One row per Sure entry a posting covers. The unique index is what stops an
    # entry from being posted twice. entry_id has no foreign key: the record has
    # to outlive the entry it describes.
    create_table :quickbooks_posting_entries, id: :uuid do |t|
      t.references :quickbooks_item, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :quickbooks_posting, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.uuid :entry_id, null: false
      # The split parent, or the entry itself when it is not a split part.
      t.uuid :root_entry_id, null: false
      t.uuid :account_id, null: false
      t.uuid :category_id
      t.date :date, null: false
      t.decimal :amount, precision: 19, scale: 4, null: false
      # Amount of the whole transaction, when this is one part of a split.
      t.decimal :root_amount, precision: 19, scale: 4, null: false
      # Set when the entry came back under a new id: see Outbox#relink_returned_entries!
      t.uuid :relinked_from
      t.datetime :relinked_at
      # The entry the member said is a different transaction.
      t.uuid :refused_root_id
      t.datetime :created_at, null: false

      t.index [ :quickbooks_item_id, :entry_id ], unique: true, name: "index_quickbooks_posting_entries_on_item_and_entry"
      t.index [ :quickbooks_item_id, :root_entry_id ], name: "index_quickbooks_posting_entries_on_item_and_root"
    end

    create_table :quickbooks_logs, id: :uuid do |t|
      t.references :quickbooks_item, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :quickbooks_posting, type: :uuid, foreign_key: { on_delete: :nullify }
      t.string :event, null: false
      t.string :level, null: false, default: "info"
      t.string :code
      t.text :message
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false

      t.index [ :quickbooks_item_id, :created_at ]
    end
  end
end
