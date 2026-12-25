# The claim a posting holds on a Sure entry, and what the entry looked like then.
class QuickbooksPostingEntry < ApplicationRecord
  belongs_to :quickbooks_item
  belongs_to :quickbooks_posting
end
