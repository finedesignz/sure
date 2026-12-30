# One transaction ready for QuickBooks, before an edition turns it into its own
# format. `account` and `counter` are the QuickbooksMappings of the two sides.
# `amount` is always positive; `kind` says which way it goes:
#
#   expense      money out of a bank account, into `counter`
#   deposit      money into a bank account, out of `counter`
#   charge       a credit card purchase, into `counter`
#   card_credit  a credit card refund or payment, out of `counter`
#   transfer     money out of `account` into `counter`, both real accounts
#
# `transfer_leg` marks one side, or both, of a movement between accounts.
QuickbooksItem::Document = Data.define(:kind, :date, :amount, :currency, :account, :counter, :payee, :memo, :entries, :transfer_leg) do
  def to_h_for_posting
    { account_key: account.key, counter_key: counter.key, payee: payee, memo: memo, transfer_leg: transfer_leg }
  end
end
