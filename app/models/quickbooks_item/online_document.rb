# Turns a posting into the QuickBooks Online record that represents it.
#
#   expense, charge, card_credit  Purchase (an expense, card charge or card refund)
#   deposit                       Deposit
#   transfer                      Transfer between bank accounts. QuickBooks
#                                 documents it for asset accounts only, so one
#                                 that touches a credit card is a JournalEntry.
#
# Each carries the posting's request_id, so it can be found again when the
# answer to a create was lost: as DocNumber where the record has one (at most 21
# characters), else at the end of its note.
class QuickbooksItem::OnlineDocument
  NOTE_LIMIT = 4000

  def initialize(posting, accounts:, multicurrency: false)
    @posting = posting
    @accounts = accounts
    @multicurrency = multicurrency
  end

  class << self
    def entity_for(posting)
      case posting.kind
      when "deposit" then "Deposit"
      when "transfer" then between_banks?(posting) ? "Transfer" : "JournalEntry"
      else "Purchase"
      end
    end

    # A condition that finds the record, and a check on what it returns.
    def lookup(posting)
      if entity_for(posting).in?(%w[Purchase JournalEntry])
        [ "DocNumber = #{Provider::QuickbooksOnline.quote(posting.request_id)}", ->(record) { record["DocNumber"] == posting.request_id } ]
      else
        # Someone may have corrected the date.
        [ "TxnDate >= '#{(posting.date - 31).iso8601}' and TxnDate <= '#{(posting.date + 31).iso8601}'", ->(record) { record["PrivateNote"].to_s.end_with?(tag(posting)) } ]
      end
    end

    # Whether a record could be the posting, though nothing marks it as one Sure
    # knows. A journal entry may come without a total, so its first line stands in.
    def alike?(posting, record)
      amount = [ record["TotalAmt"], record["Amount"], record.dig("Line", 0, "Amount") ].find { |value| value.to_d.nonzero? }
      amount.to_d == posting.amount.round(2) && !QuickbooksPosting.marked?(record.values_at("DocNumber", "PrivateNote"))
    end

    def tag(posting)
      "[Sure #{posting.request_id}]"
    end

    private
      def between_banks?(posting)
        posting.account_mapping.bank? && posting.counter_mapping.bank?
      end
  end

  def to_json
    { "TxnDate" => posting.date.iso8601 }.merge(record).merge(currency).to_json
  end

  private
    attr_reader :posting, :accounts

    def record
      case self.class.entity_for(posting)
      when "Purchase" then purchase
      when "Deposit" then deposit
      when "Transfer" then transfer
      when "JournalEntry" then journal_entry
      end
    end

    def purchase
      {
        "PaymentType" => posting.kind == "expense" ? "Cash" : "CreditCard",
        "Credit" => (true if posting.kind == "card_credit"),
        "AccountRef" => account,
        "DocNumber" => posting.request_id,
        "PrivateNote" => note,
        "Line" => [ line("AccountBasedExpenseLineDetail", { "AccountRef" => counter }) ]
      }.compact
    end

    def deposit
      { "DepositToAccountRef" => account, "PrivateNote" => tagged_note,
        "Line" => [ line("DepositLineDetail", { "AccountRef" => counter }) ] }
    end

    def transfer
      { "FromAccountRef" => account, "ToAccountRef" => counter, "Amount" => amount, "PrivateNote" => tagged_note }
    end

    def journal_entry
      { "DocNumber" => posting.request_id, "PrivateNote" => note,
        "Line" => [ line("JournalEntryLineDetail", { "PostingType" => "Debit", "AccountRef" => counter }),
                    line("JournalEntryLineDetail", { "PostingType" => "Credit", "AccountRef" => account }) ] }
    end

    def line(detail_type, detail)
      { "Amount" => amount, "DetailType" => detail_type, "Description" => note, detail_type => detail }
    end

    def account
      { "value" => accounts.id_for(posting.account_mapping) }
    end

    def counter
      { "value" => accounts.id_for(posting.counter_mapping) }
    end

    # Transfer takes its currency from its accounts.
    def currency
      return {} if !@multicurrency || self.class.entity_for(posting) == "Transfer"

      { "CurrencyRef" => { "value" => posting.currency } }
    end

    # Always exactly two decimals, written as a JSON number.
    def amount
      posting.amount.round(2).to_f
    end

    def note
      @note ||= [ posting.payee, posting.memo ].compact_blank.uniq.join(" - ").first(NOTE_LIMIT)
    end

    def tagged_note
      tag = self.class.tag(posting)
      "#{note.first(NOTE_LIMIT - tag.length - 1)} #{tag}".strip
    end
end
