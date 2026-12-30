require "test_helper"

class QuickbooksItem::PlannerTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  setup do
    @item = create_quickbooks_item
    @checking = accounts(:depository)
    @card = accounts(:credit_card)
  end

  test "names each kind of transaction by its account and direction" do
    create_settled_transaction(account: @checking, amount: 12.5, name: "Lunch")
    create_settled_transaction(account: @checking, amount: -900, name: "Pay")
    create_settled_transaction(account: @card, amount: 40, name: "Dinner")
    create_settled_transaction(account: @card, amount: -8, name: "Refund")

    kinds = plan.documents.to_h { |document| [ document.memo, [ document.kind, document.amount.to_s ] ] }

    assert_equal({ "Lunch" => [ "expense", "12.5" ], "Pay" => [ "deposit", "900.0" ],
                   "Dinner" => [ "charge", "40.0" ], "Refund" => [ "card_credit", "8.0" ] }, kinds)
  end

  test "keeps the name of an account the sender can't open out of the memo" do
    private_account = accounts(:connected)
    private_account.update!(owner: users(:family_member), name: "Secret Savings")
    create_settled_transfer(from: @checking, to: private_account).tap do |transfer|
      transfer.outflow_transaction.entry.update!(name: "Transfer to Secret Savings")
    end
    create_settled_transaction(account: @checking, amount: 3, name: "Transfer fee — Transfer to Secret Savings")
    create_settled_transaction(account: @checking, amount: 4, name: "Payment to John Smith")

    assert_equal [ "Payment to John Smith", "Transfer", "Transfer" ], plan.documents.map(&:memo).sort
  end

  test "keeps a renamed private account's old name out of the memo" do
    private_account = accounts(:connected)
    transfer = create_settled_transfer(from: @checking, to: private_account)
    transfer.outflow_transaction.entry.update!(name: "Transfer to Secret Savings")
    fee = create_settled_transaction(account: @checking, amount: 2, name: "Transfer fee — Transfer to Secret Savings")
    fee.entryable.update!(transfer_id: transfer.id)
    rejected = create_settled_transaction(account: @checking, amount: 7, name: "Transfer to Secret Savings")
    other = create_settled_transaction(account: private_account, amount: -7)
    RejectedTransfer.create!(outflow_transaction_id: rejected.entryable_id, inflow_transaction_id: other.entryable_id)
    private_account.update!(owner: users(:family_member), name: "Renamed Since")

    assert_equal [ "Transfer", "Transfer", "Transfer" ], plan.documents.map(&:memo)
  end

  test "keeps the description of a transaction that only reads like a transfer" do
    paid = create_settled_transaction(account: @checking, amount: 60, name: "Payment to Dr. Smith")
    paid.update!(source: "plaid", external_id: "p-1")
    other = create_settled_transaction(account: accounts(:connected), amount: -60)
    RejectedTransfer.create!(outflow_transaction_id: paid.entryable_id, inflow_transaction_id: other.entryable_id)
    accounts(:connected).update!(owner: users(:family_member))
    transfer = create_settled_transfer
    transfer.outflow_transaction.entry.update!(name: "Payment to Visa ending 1234")

    assert_equal [ "Payment to Dr. Smith", "Payment to Visa ending 1234" ], plan.documents.map(&:memo).grep(/to /).sort
  end

  test "books a document against its account and category" do
    create_settled_transaction(merchant: merchants(:netflix))

    document = plan.documents.sole

    assert_equal QuickbooksMapping.key_for(@checking), document.account.key
    assert_equal QuickbooksMapping.key_for(categories(:food_and_drink)), document.counter.key
    assert_equal merchants(:netflix).name, document.payee
  end

  test "sends only chosen accounts, from the start date, that the sender can open" do
    create_settled_transaction(account: accounts(:connected))
    create_settled_transaction(date: @item.start_date - 1.day)
    create_settled_transaction(date: 1.day.from_now.to_date)
    @checking.update!(owner: users(:family_member))
    create_settled_transaction(account: @checking)

    assert_empty plan.documents
    assert_equal 0, plan.waiting.values.sum
  end

  test "leaves out pending and excluded transactions" do
    create_settled_transaction.entryable.update!(extra: { "plaid" => { "pending" => true } })
    create_settled_transaction.update!(excluded: true)

    assert_empty plan.documents
  end

  test "waits a day for a new transaction to settle" do
    create_settled_transaction.update_columns(created_at: 1.hour.ago)

    assert_empty plan.documents
    assert_equal({ settling: 1 }, plan.waiting)
  end

  test "waits for a category unless told to send without one" do
    create_settled_transaction(category: nil, amount: 5)
    create_settled_transaction(category: nil, amount: -5)

    assert_equal({ uncategorized: 2 }, plan.waiting)

    @item.update!(send_uncategorized: true)
    assert_equal [ QuickbooksMapping::UNCATEGORIZED_EXPENSE, QuickbooksMapping::UNCATEGORIZED_INCOME ],
                 plan.documents.map { |document| document.counter.key }.sort
  end

  test "leaves another currency out" do
    create_settled_transaction(currency: "EUR")

    assert_empty plan.documents
    assert_equal({ foreign_currency: 1 }, plan.waiting)
  end

  test "books a confirmed transfer once, from the leg money leaves" do
    transfer = create_settled_transfer

    document = plan.documents.sole

    assert_equal "transfer", document.kind
    assert_equal QuickbooksMapping.key_for(@checking), document.account.key
    assert_equal QuickbooksMapping.key_for(@card), document.counter.key
    assert_equal [ transfer.outflow_transaction.entry.id, transfer.inflow_transaction.entry.id ], document.entries.map(&:id)
  end

  test "waits for a suggested transfer to be reviewed" do
    create_settled_transfer(status: "pending")

    assert_empty plan.documents
    assert_equal({ transfer_to_review: 2 }, plan.waiting)
  end

  test "waits for both legs of a transfer to settle" do
    create_settled_transfer.inflow_transaction.entry.update_columns(created_at: 1.hour.ago)

    assert_empty plan.documents
  end

  test "books a transfer to an account that is not chosen against the clearing account" do
    create_settled_transfer(to: accounts(:connected))

    document = plan.documents.sole

    assert_equal "expense", document.kind
    assert_equal QuickbooksMapping::TRANSFER_CLEARING, document.counter.key
  end

  test "a leg whose other leg was already sent clears against it" do
    transfer = create_settled_transfer(to: accounts(:connected))
    send_only_document
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)

    document = plan.documents.sole

    assert_equal "deposit", document.kind
    assert_equal QuickbooksMapping::TRANSFER_CLEARING, document.counter.key
    assert_equal [ transfer.inflow_transaction.entry.id ], document.entries.map(&:id)
  end

  test "a leg matched after the other was sent as an expense cancels it out there" do
    @item.update!(send_uncategorized: true)
    paid = create_settled_transaction(amount: 250, category: nil)
    send_only_document
    received = create_settled_transaction(account: @card, amount: -250, category: nil)
    Transfer.create!(outflow_transaction: paid.entryable, inflow_transaction: received.entryable, status: "confirmed")

    document = plan.documents.sole

    assert_equal [ "card_credit", QuickbooksMapping::UNCATEGORIZED_EXPENSE ], [ document.kind, document.counter.key ]
  end

  test "holds a leg whose other leg was sent as part of a different transfer" do
    transfer = create_settled_transfer
    send_only_document
    paid = transfer.outflow_transaction
    transfer.destroy!
    received = create_settled_transaction(account: @card, amount: -250, category: nil)
    Transfer.create!(outflow_transaction: paid.reload, inflow_transaction: received.entryable, status: "confirmed")

    assert_empty plan.documents
    assert_equal({ transfer_changed: 1 }, plan.waiting)
  end

  test "a card payment with no matching leg goes to the clearing account" do
    create_settled_transaction(category: nil, kind: "cc_payment")

    assert_equal QuickbooksMapping::TRANSFER_CLEARING, plan.documents.sole.counter.key
  end

  test "sends the parts of a split, not the whole" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)

    assert_equal [ 40, 60 ], plan.documents.map { |document| document.amount.to_i }.sort
  end

  test "does not send parts of a transaction QuickBooks holds whole" do
    entry = create_settled_transaction(amount: 100)
    @item.outbox.claim(plan.documents.sole)
    split_settled(entry, 60, 40)

    assert_empty plan.documents
    assert_equal({ split_changed: 2 }, plan.waiting)
  end

  test "does not send the whole of a transaction QuickBooks holds in parts" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)
    plan.documents.each { |document| @item.outbox.claim(document) }
    entry.reload.unsplit!

    assert_empty plan.documents
    assert_equal({ split_changed: 1 }, plan.waiting)
  end

  test "does not send a transfer whose other leg is part of a transaction QuickBooks holds whole" do
    received = create_settled_transaction(account: @card, amount: -100)
    @item.outbox.claim(plan.documents.sole)
    split_settled(received, -60, -40)
    paid = create_settled_transaction(amount: 60)
    Transfer.create!(outflow_transaction: paid.entryable, inflow_transaction: received.child_entries.find_by!(amount: -60).entryable, status: "confirmed")

    assert_empty plan.documents
  end

  test "nor one that can't be sent together with it" do
    paid = create_settled_transaction(amount: 100)
    @item.outbox.claim(plan.documents.sole)
    split_settled(paid, 60, 40)
    received = create_settled_transaction(account: @card, amount: -60)
    Transfer.create!(outflow_transaction: paid.child_entries.find_by!(amount: 60).entryable, inflow_transaction: received.entryable, status: "confirmed")
    @item.mappings.find_by!(key: QuickbooksMapping.key_for(@checking)).update!(enabled: false)

    assert_empty plan.documents
    assert_equal({ split_changed: 1 }, plan.waiting)
  end

  test "holds a leg until QuickBooks confirms the other" do
    create_settled_transfer(to: accounts(:connected))
    posting = @item.outbox.claim(plan.documents.sole)
    @item.outbox.attempt!(posting, "body")
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)
    assert_equal({ transfer_unconfirmed: 1 }, plan.waiting)

    @item.outbox.confirm!(posting, remote_type: "Purchase", remote_id: "1")
    assert_equal 1, plan.documents.size
  end

  test "holds a transfer whose legs no longer match" do
    transfer = create_settled_transfer
    transfer.inflow_transaction.entry.update_columns(amount: -300)

    assert_empty plan.documents
    assert_equal({ transfer_changed: 2 }, plan.waiting)
  end

  test "holds a leg whose other leg QuickBooks refused" do
    create_settled_transfer(to: accounts(:connected))
    @item.outbox.reject!(@item.outbox.claim(plan.documents.sole), code: "6210", message: "Closed")
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)

    assert_empty plan.documents
    assert_equal({ transfer_refused: 1 }, plan.waiting)
  end

  test "holds a leg whose other leg was edited after it was sent" do
    transfer = create_settled_transfer(to: accounts(:connected))
    send_only_document
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)
    transfer.outflow_transaction.entry.update_columns(amount: 300)
    transfer.inflow_transaction.entry.update_columns(amount: -300)

    assert_empty plan.documents
    assert_equal({ transfer_changed: 1 }, plan.waiting)
  end

  test "still sends the parts left when only one part was sent" do
    entry = create_settled_transaction(amount: 100)
    split_settled(entry, 60, 40)
    @item.outbox.claim(plan.documents.first)

    assert_equal 1, plan.documents.size
    assert_empty plan.waiting
  end

  private
    def send_only_document
      posting = @item.outbox.claim(plan.documents.sole)
      @item.outbox.confirm!(posting, remote_type: "Purchase", remote_id: "1")
    end

    # A fresh planner each time, as every sync gets.
    def plan
      @item.reload.planner
    end
end
