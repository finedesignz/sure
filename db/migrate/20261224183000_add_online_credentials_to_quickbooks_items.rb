class AddOnlineCredentialsToQuickbooksItems < ActiveRecord::Migration[8.1]
  def change
    change_table :quickbooks_items, bulk: true do |t|
      t.string :environment
      t.string :client_id
      t.text :client_secret
      t.text :access_token
      t.text :refresh_token
      t.datetime :access_token_expires_at
    end
  end
end
