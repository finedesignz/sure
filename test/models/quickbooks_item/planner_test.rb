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
    @item.outbox.claim(plan.documents.sole)
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)

    document = plan.documents.sole

    assert_equal "deposit", document.kind
    assert_equal QuickbooksMapping::TRANSFER_CLEARING, document.counter.key
    assert_equal [ transfer.inflow_transaction.entry.id ], document.entries.map(&:id)
  end

  test "a leg matched after the other was sent as an expense cancels it out there" do
    @item.update!(send_uncategorized: true)
    paid = create_settled_transaction(amount: 250, category: nil)
    @item.outbox.claim(plan.documents.sole)
    received = create_settled_transaction(account: @card, amount: -250, category: nil)
    Transfer.create!(outflow_transaction: paid.entryable, inflow_transaction: received.entryable, status: "confirmed")

    document = plan.documents.sole

    assert_equal [ "card_credit", QuickbooksMapping::UNCATEGORIZED_EXPENSE ], [ document.kind, document.counter.key ]
  end

  test "holds a leg whose other leg was sent as part of a different transfer" do
    transfer = create_settled_transfer
    @item.outbox.claim(plan.documents.sole)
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
    split(entry, 60, 40)

    assert_equal [ 40, 60 ], plan.documents.map { |document| document.amount.to_i }.sort
  end

  test "does not send parts of a transaction QuickBooks holds whole" do
    entry = create_settled_transaction(amount: 100)
    @item.outbox.claim(plan.documents.sole)
    split(entry, 60, 40)

    assert_empty plan.documents
    assert_equal({ split_changed: 2 }, plan.waiting)
  end

  test "does not send the whole of a transaction QuickBooks holds in parts" do
    entry = create_settled_transaction(amount: 100)
    split(entry, 60, 40)
    plan.documents.each { |document| @item.outbox.claim(document) }
    entry.reload.unsplit!

    assert_empty plan.documents
    assert_equal({ split_changed: 1 }, plan.waiting)
  end

  test "does not send a transfer whose other leg is part of a transaction QuickBooks holds whole" do
    received = create_settled_transaction(account: @card, amount: -100)
    @item.outbox.claim(plan.documents.sole)
    split(received, -60, -40)
    paid = create_settled_transaction(amount: 60)
    Transfer.create!(outflow_transaction: paid.entryable, inflow_transaction: received.child_entries.find_by!(amount: -60).entryable, status: "confirmed")

    assert_empty plan.documents
  end

  test "an account deleted and imported again is not sent again" do
    entry = create_settled_transaction(account: accounts(:connected), amount: 30)
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)
    @item.outbox.claim(plan.documents.sole)
    entry.destroy!
    Entry.where(account: accounts(:connected)).delete_all
    accounts(:connected).destroy!

    again = create_settled_transaction(amount: 30, name: "Under another name")
    assert_equal({ sent_before: 1 }, plan.waiting)
    assert_empty plan.documents

    another = create_settled_transaction(amount: 30)
    assert_equal [ another.id ], plan.ready_entry_ids(limit: 5)
    assert_equal 1, @item.planner(only: [ another.id ]).documents.size
    assert_empty @item.planner(only: [ again.id ]).documents
  end

  test "a deleted transaction holds back no other account's" do
    entry = create_settled_transaction(amount: 30)
    @item.outbox.claim(plan.documents.sole)
    entry.destroy!
    create_settled_transaction(account: @card, amount: 30)

    assert_equal 1, plan.documents.size
  end

  test "still sends the parts left when only one part was sent" do
    entry = create_settled_transaction(amount: 100)
    split(entry, 60, 40)
    @item.outbox.claim(plan.documents.first)

    assert_equal 1, plan.documents.size
    assert_empty plan.waiting
  end

  private
    # A fresh planner each time, as every sync gets.
    def plan
      @item.reload.planner
    end

    def split(entry, *amounts)
      entry.split!(amounts.map { |amount| { name: "Part #{amount}", amount: amount, category_id: categories(:food_and_drink).id } })
      entry.child_entries.each { |child| child.update_columns(created_at: 3.days.ago) }
    end
end
