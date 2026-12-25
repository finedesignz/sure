# The claim a posting holds on a Sure entry, and what the entry looked like then.
class QuickbooksPostingEntry < ApplicationRecord
  belongs_to :quickbooks_item
  belongs_to :quickbooks_posting

  # What the transactions that took over a posting are called in Sure now.
  # @return [Hash] posting id => name
  def self.returned_names(postings)
    where(quickbooks_posting_id: postings.map(&:id)).where.not(relinked_at: nil)
      .joins("JOIN entries ON entries.id = quickbooks_posting_entries.root_entry_id")
      .distinct.pluck(:quickbooks_posting_id, "entries.name")
      .group_by(&:first).transform_values { |rows| rows.map(&:last).to_sentence }
  end
end
