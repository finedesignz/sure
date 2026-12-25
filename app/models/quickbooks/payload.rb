# A ledger line as the QuickBooks Online object that books it.
class Quickbooks::Payload
  NOTE_LIMIT = 4000

  # What ends every note, so that a transaction whose answer was lost can be
  # looked for.
  def self.marker(request_id)
    "[Sure #{request_id.first(8)}]"
  end

  # @return [Array(String, Hash)] the resource name and its body
  def self.build(line, chart, request_id:, currency: nil)
    new(line, chart, request_id, currency).build
  end

  def initialize(line, chart, request_id, currency)
    @line = line
    @marker = self.class.marker(request_id)
    @account = chart.reference(line.source_key)
    @other = chart.reference(line.other_key)
    @currency = currency
  end

  def build
    resource, body = case line.kind
    when :expense then purchase("Cash")
    when :card_charge then purchase("CreditCard")
    when :card_credit then purchase("CreditCard", Credit: true)
    when :deposit then deposit
    when :transfer then transfer
    when :journal then journal_entry
    end

    common = { TxnDate: line.date.iso8601, PrivateNote: "#{note} #{marker}" }
    common[:CurrencyRef] = { value: currency } if currency
    [ resource, body.merge(common) ]
  end

  private
    attr_reader :line, :marker, :account, :other, :currency

    def purchase(payment_type, **attributes)
      detail = { Amount: amount, Description: note, DetailType: "AccountBasedExpenseLineDetail", AccountBasedExpenseLineDetail: { AccountRef: other } }
      [ "Purchase", { PaymentType: payment_type, AccountRef: account, Line: [ detail ], **attributes } ]
    end

    def deposit
      detail = { Amount: amount, Description: note, DetailType: "DepositLineDetail", DepositLineDetail: { AccountRef: other } }
      [ "Deposit", { DepositToAccountRef: account, Line: [ detail ] } ]
    end

    def transfer
      [ "Transfer", { Amount: amount, FromAccountRef: paid_from, ToAccountRef: paid_to } ]
    end

    # Money leaves the credited account and arrives in the debited one, for
    # assets and liabilities alike.
    def journal_entry
      lines = [ [ "Debit", paid_to ], [ "Credit", paid_from ] ].map do |posting_type, reference|
        { Amount: amount, Description: note, DetailType: "JournalEntryLineDetail", JournalEntryLineDetail: { PostingType: posting_type, AccountRef: reference } }
      end
      [ "JournalEntry", { Line: lines } ]
    end

    def paid_from
      line.cents.positive? ? account : other
    end

    def paid_to
      line.cents.positive? ? other : account
    end

    def amount
      line.amount.to_f
    end

    # Sure names a transfer after its other account, which stays unnamed when
    # the member cannot open it.
    def note
      return "Transfer" if line.undisclosed?

      @note ||= [ line.entry.entryable.merchant&.name, line.entry.name ].compact_blank.uniq.join(" - ").first(NOTE_LIMIT - marker.length - 1)
    end
end
