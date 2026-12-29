class AddWebConnectorToQuickbooks < ActiveRecord::Migration[8.1]
  def change
    change_table :quickbooks_items, bulk: true do |t|
      t.string :web_connector_username
      t.string :web_connector_password_digest
      # Stamped into the company file by the Web Connector.
      t.string :web_connector_file_id
      t.datetime :web_connector_seen_at
      # Where QuickBooks keeps the company file, as the Web Connector reports it.
      t.string :company_file
      # Another company file it found open, until the member says whether it is the same.
      t.string :pending_company_name
      t.string :pending_company_file
      # The last answered request, whose recovery record QuickBooks may now drop.
      t.string :answered_request_id
      # Whether QuickBooks named the home currency, which it does only for a
      # company with several. Otherwise the member can correct it.
      t.boolean :home_currency_from_company, null: false, default: false

      t.index :web_connector_username, unique: true
    end

    create_table :quickbooks_web_connector_sessions, id: :uuid do |t|
      # One row per connection: a second session can't run beside the first.
      t.references :quickbooks_item, type: :uuid, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :posting, type: :uuid, foreign_key: { to_table: :quickbooks_postings, on_delete: :nullify }
      t.string :ticket_digest, null: false
      t.datetime :expires_at, null: false
      # The request QuickBooks has not answered yet.
      t.string :step
      t.jsonb :state, null: false, default: {}
      t.integer :postings_count, null: false, default: 0
      t.integer :postings_total, null: false, default: 0
      t.text :last_error
      t.timestamps

      t.index :ticket_digest, unique: true
    end
  end
end
