# Finds sent transactions whose entry is gone from Sure and that seem to be back
# under a new id.
#
# Whole transactions are compared, because a split may differ this time: same date
# and amount, in the same account or, when that is gone too, in one added since it
# was sent. Each sent transaction accounts for one entry, so a second real one just
# like it still goes.
class QuickbooksItem::ReturnedEntries
  def initialize(item)
    @item = item
  end

  # @return [Array<Array(Array<QuickbooksPostingEntry>, Entry)>] the claims of one
  #   sent transaction, and the entry that stands for it now
  def matches
    match(gone(item.posting_entries))
  end

  # Entries that seem to be what another connection sent to the same company. Sure
  # can't settle those here: the record belongs to the other connection.
  # @return [Set<String>] entry ids, of the whole for a split
  def sent_elsewhere_ids
    match(gone(claims_elsewhere)).map { |_claims, root| root.id }.to_set
  end

  private
    attr_reader :item

    def money(date, amount)
      [ date, amount.to_d ]
    end

    def match(sent)
      return [] if sent.empty?

      by_money = sent.group_by { |claims| money(claims.first.date, claims.first.root_amount) }
      unsent_roots(sent.map { |claims| claims.first.date }.uniq).filter_map do |root|
        candidates = by_money[money(root.date, root.amount)] or next
        index = candidates.index { |claims| claims.first.account_id == root.account_id } ||
          candidates.index { |claims| replaced?(claims.first, root.account) } or next

        [ candidates.delete_at(index), root ]
      end
    end

    # What never left Sure doesn't count. Only the account, or a company Intuit
    # itself identifies, ties a claim to this family.
    def claims_elsewhere
      claims = item.company_posting_entries.where.not(quickbooks_item_id: item.id)
        .where(quickbooks_posting_id: QuickbooksPosting.sent.or(QuickbooksPosting.unanswered).select(:id))
      item.online? ? claims : claims.where(account_id: item.enabled_account_ids)
    end

    # Claims by transaction, for those with no entry left.
    def gone(claims)
      claims.includes(:quickbooks_posting).joins(:quickbooks_posting)
        .where.not(quickbooks_postings: { status: "rejected" })
        .where(<<~SQL.squish)
          NOT EXISTS (
            SELECT 1 FROM entries
            WHERE entries.id IN (quickbooks_posting_entries.entry_id, quickbooks_posting_entries.root_entry_id)
          )
        SQL
        .order(:date, :created_at, :id).group_by { |claim| [ claim.quickbooks_item_id, claim.root_entry_id ] }.values
    end

    def unsent_roots(dates)
      ids = item.planner.unclaimed_entries.where(date: dates).pluck(Arel.sql("COALESCE(entries.parent_entry_id, entries.id)")).uniq
      Entry.where(id: ids).where.not(id: item.company_posting_entries.select(:root_entry_id))
        .where.not(id: item.posting_entries.where.not(refused_root_id: nil).select(:refused_root_id))
        .includes(:account).order(:date, :created_at, :id)
    end

    def replaced?(claim, account)
      account.created_at > claim.created_at && account_gone?(claim)
    end

    # An account another member took along isn't gone.
    def account_gone?(claim)
      return !Account.exists?(claim.account_id) unless claim.quickbooks_item_id == item.id

      @existing_account_ids ||= item.family.accounts.pluck(:id).to_set
      @existing_account_ids.exclude?(claim.account_id)
    end
end
