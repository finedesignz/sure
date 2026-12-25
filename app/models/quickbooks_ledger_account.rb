# Which QuickBooks account stands for a Sure account or category. Kept once
# made, so renaming either side never starts a second account.
class QuickbooksLedgerAccount < ApplicationRecord
  belongs_to :quickbooks_connection

  validates :source_key, presence: true, uniqueness: { scope: :quickbooks_connection_id }
  validates :remote_id, :remote_name, presence: true
end
