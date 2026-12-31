# Shared by the records listed on the reimbursements and open questions pages.
module TransactionFollowup
  extend ActiveSupport::Concern

  included do
    # Not `transaction`: Active Record already defines that.
    belongs_to :txn, class_name: "Transaction", foreign_key: :transaction_id

    scope :for_entries, ->(entries) {
      where(transaction_id: entries.where(entryable_type: "Transaction").reselect(:entryable_id))
    }

    scope :with_entry, -> {
      includes(txn: [ :category, :merchant, { entry: :account } ])
    }
  end

  class_methods do
    # The records on accounts the user can see. Closed accounts stay out, as on
    # the transactions page.
    def visible_to(user)
      for_entries(entries_of(user).merge(Account.accessible_by(user)))
    end

    # The records the user may change: the same access notes and tags need.
    def annotatable_by(user)
      for_entries(entries_of(user).merge(Account.annotatable_by(user)))
    end

    private
      def entries_of(user)
        user.family.entries.joins(:account).merge(Account.visible)
      end
  end

  delegate :entry, to: :txn
end
