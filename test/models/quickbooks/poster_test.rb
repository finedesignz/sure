require "test_helper"

class Quickbooks::PosterTest < ActiveSupport::TestCase
  include EntriesTestHelper, QuickbooksTestHelper

  setup do
    @family = families(:dylan_family)
    @checking = accounts(:depository)
    @card = accounts(:credit_card)
    [ @checking, @card ].each { |account| account.entries.destroy_all }
    @checking.update!(name: "Checking")
    @card.update!(name: "Visa")
    @food = categories(:food_and_drink)
    @food.update!(name: "Dining", parent: nil)
    @day = Date.new(2020, 3, 14)
    @company = quickbooks_company(accounts: [ [ "Checking", "Bank" ] ])
    @connection = quickbooks_connection(accounts: [ @checking, @card ])
  end

  test "books each kind of transaction as QuickBooks expects it" do
    spend(account: @checking, amount: 12.34, name: "Lunch")
    spend(account: @checking, amount: -50, name: "Refund")
    spend(account: @card, amount: 20, name: "Dinner")
    spend(account: @card, amount: -5, name: "Returned")

    assert_equal 4, send_books[:posted]

    lunch, dinner, returned = @company.of("Purchase").index_by { |purchase| purchase["Line"].first["Description"] }.values_at("Lunch", "Dinner", "Returned")
    assert_equal [ "Cash", 12.34, "2020-03-14" ], [ lunch["PaymentType"], lunch["Line"].first["Amount"], lunch["TxnDate"] ]
    assert_equal @company.account_id("Checking"), lunch.dig("AccountRef", "value")
    assert_equal @company.account_id("Dining"), lunch["Line"].first.dig("AccountBasedExpenseLineDetail", "AccountRef", "value")
    assert_equal [ "CreditCard", nil ], dinner.values_at("PaymentType", "Credit")
    assert_equal [ "CreditCard", true, 5.0 ], [ *returned.values_at("PaymentType", "Credit"), returned["Line"].first["Amount"] ]

    refund = @company.of("Deposit").sole
    assert_equal @company.account_id("Checking"), refund.dig("DepositToAccountRef", "value")
    assert_equal [ 50.0, @company.account_id("Dining") ], [ refund["Line"].first["Amount"], refund["Line"].first.dig("DepositLineDetail", "AccountRef", "value") ]
  end

  test "a second run sends nothing again" do
    spend(amount: 10)

    assert_equal 1, send_books[:posted]
    assert_no_difference -> { @company.requests.size } do
      assert_equal 0, send_books[:posted]
    end
  end

  test "a lost answer is settled with the same request, and nothing is booked twice" do
    entry = spend(amount: 10)
    @company.fail_next("Purchase", :unavailable, after: true)

    assert_raises(Provider::QuickbooksOnline::Error) { send_books }
    assert @connection.postings.sole.sending?

    # Even an edit in between resends what went out first.
    entry.update!(amount: 11)
    assert_equal 1, send_books[:posted]

    assert_equal [ 10.0 ], @company.of("Purchase").map { |purchase| purchase["Line"].first["Amount"] }
    assert_equal 1, @company.requests.select { |resource, *| resource == "Purchase" }.map(&:second).uniq.size
    posting = @connection.postings.sole
    assert posting.posted?
    assert posting.changed_at, "the edit is reported"
  end

  test "a transaction whose answer was lost is found even when QuickBooks forgot the request" do
    spend(amount: 10)
    @company.fail_next("Purchase", :unavailable, after: true)
    assert_raises(Provider::QuickbooksOnline::Error) { send_books }
    @company.forget_requests

    assert_equal 1, send_books[:posted]
    assert_equal 1, @company.of("Purchase").size
  end

  test "a crash before the request went out leaves nothing lost or doubled" do
    spend(amount: 10)
    @company.fail_next("Purchase", :unavailable)
    assert_raises(Provider::QuickbooksOnline::Error) { send_books }
    assert_empty @company.of("Purchase")

    assert_equal 1, send_books[:posted]
    assert_equal 1, @company.of("Purchase").size
  end

  test "a refused transaction does not stop the rest and is built anew next time" do
    spend(amount: 10, name: "Bad")
    spend(amount: 20, name: "Good", date: @day + 1)
    @company.fail_next("Purchase", :rejected, message: "Account period closed")

    assert_equal({ posted: 1, failed: 1 }, send_books.slice(:posted, :failed))
    refused = @connection.postings.failed.sole
    assert_equal [ "Bad", "Account period closed" ], [ refused.description, refused.error ]

    first_request = refused.request_id
    @checking.entries.find_by!(name: "Bad").update!(amount: 15)
    assert_equal 1, send_books[:posted]
    assert_not_equal first_request, refused.reload.request_id
    assert_equal [ 15.0, 20.0 ], @company.of("Purchase").map { |purchase| purchase["Line"].first["Amount"] }.sort
  end

  test "a refused entry since excluded is dropped" do
    entry = spend(amount: 10)
    @company.fail_next("Purchase", :rejected)
    send_books

    entry.update!(excluded: true)
    assert_equal 0, send_books[:failed]
    assert_empty @connection.postings.reload
  end

  test "an entry edited or deleted after it was sent is reported and never resent" do
    edited = spend(amount: 10, name: "Edited")
    deleted = spend(amount: 20, name: "Deleted")
    spend(amount: 30, name: "Same")
    send_books

    edited.update!(amount: 11)
    deleted.destroy!
    assert_no_difference(-> { @company.requests.size }) { send_books }
    assert_equal %w[Deleted Edited], @connection.postings.changed_since.order(:description).pluck(:description)

    edited.update!(amount: 10)
    send_books
    assert_equal %w[Deleted], @connection.postings.changed_since.pluck(:description)
  end

  test "an account no longer sent is not reported as changed" do
    spend(amount: 10)
    send_books

    @connection.update!(account_ids: [ @card.id ])
    send_books

    assert_empty @connection.postings.changed_since
  end

  test "transfers are booked once: between banks as a transfer, a card payment as a journal entry" do
    savings = @family.accounts.create!(name: "Savings", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_admin))
    @connection.update!(account_ids: [ @checking, @card, savings ].map(&:id))
    create_transfer(from_account: @checking, to_account: savings, amount: 100, date: @day)
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)

    assert_equal 2, send_books[:posted]

    transfer = @company.of("Transfer").sole
    assert_equal [ 100.0, @company.account_id("Checking"), @company.account_id("Savings") ],
                 [ transfer["Amount"], transfer.dig("FromAccountRef", "value"), transfer.dig("ToAccountRef", "value") ]
    sides = @company.of("JournalEntry").sole["Line"].to_h { |line| [ line.dig("JournalEntryLineDetail", "PostingType"), [ line["Amount"], line.dig("JournalEntryLineDetail", "AccountRef", "value") ] ] }
    assert_equal({ "Debit" => [ 75.0, @company.account_id("Visa") ], "Credit" => [ 75.0, @company.account_id("Checking") ] }, sides)
  end

  test "a transfer from an account that is not sent is booked from the leg that is" do
    @connection.update!(account_ids: [ @card.id ])
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)

    assert_equal 1, send_books[:posted]
    sides = @company.of("JournalEntry").sole["Line"].to_h { |line| [ line.dig("JournalEntryLineDetail", "PostingType"), line.dig("JournalEntryLineDetail", "AccountRef", "value") ] }
    assert_equal({ "Debit" => @company.account_id("Visa"), "Credit" => @company.account_id("Checking") }, sides)
  end

  # Whatever happens to entries after they were sent, no account may ever
  # receive the same money twice.
  test "legs sent on their own are not booked again once matched as a transfer" do
    out = spend(account: @checking, amount: 75, name: "To card")
    send_books
    inflow = spend(account: @card, amount: -75, name: "Payment")
    match(out, inflow)

    assert_held_back 0
    assert_equal [ "To card" ], changed
  end

  test "an inflow sent on its own holds back the transfer it turns out to be" do
    inflow = spend(account: @card, amount: -75, name: "Payment")
    send_books
    out = spend(account: @checking, amount: 75, name: "To card")
    match(out, inflow)

    assert_held_back 1
    assert_equal [ "Payment" ], changed
  end

  test "the leg inside a sent transfer is not booked on its own when the match is undone" do
    unmatch(create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day).tap { send_books })

    assert_held_back 1
    assert_equal 1, changed.size
  end

  test "a leg of a sent transfer matched to another entry is not booked again" do
    _, inflow = unmatch(create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day).tap { send_books })
    match(spend(account: @checking, amount: 75, name: "Another"), inflow)

    assert_held_back 1
  end

  test "splitting a leg of a sent transfer does not book its parts" do
    _, inflow = unmatch(create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day).tap { send_books })
    split(inflow, -40, -35)

    assert_held_back 2
  end

  test "splitting a sent transaction does not send its parts" do
    entry = spend(amount: 100, name: "Big shop")
    send_books
    split(entry, 60, 40)

    assert_held_back 2
    assert_equal [ "Big shop" ], changed
  end

  test "splitting again after the parts were sent does not send the new parts" do
    entry = spend(amount: 100, name: "Big shop")
    split(entry, 60, 40)
    assert_equal 2, send_books[:posted]
    entry.reload.resplit!([ { name: "Part 0", amount: 60, category_id: @food.id }, { name: "Part 1", amount: 40, category_id: @food.id } ])
    assert_held_back 0
    assert_empty changed, "the same parts under new ids"

    entry.reload.resplit!([ { name: "Part 0", amount: 70, category_id: @food.id }, { name: "Part 1", amount: 30, category_id: @food.id } ])
    assert_held_back 2
    assert_equal 2, changed.size
    assert_equal 100.0, booked_from(@checking)
  end

  test "undoing a sent split does not send the whole" do
    entry = spend(amount: 100, name: "Big shop")
    split(entry, 60, 40)
    send_books
    entry.reload.unsplit!

    assert_held_back 1
  end

  test "parts of one split are sent as each becomes ready" do
    entry = spend(amount: 100, name: "Big shop")
    entry.split!([ { name: "A", amount: 60, category_id: @food.id }, { name: "B", amount: 40, category_id: nil } ])
    assert_equal({ posted: 1, uncategorized: 1 }, send_books.slice(:posted, :uncategorized))

    Entry.find_by!(name: "B").entryable.update!(category: @food)
    assert_equal({ posted: 1, blocked: 0 }, send_books.slice(:posted, :blocked))
    assert_equal 100.0, booked_from(@checking)
  end

  test "an account deleted and imported again is not sent again" do
    spend(amount: 10, name: "Lunch")
    spend(amount: 10, name: "Coffee")
    send_books
    @checking.entries.reload.destroy_all
    again = @family.accounts.create!(name: "Checking", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_admin))
    @connection.update!(account_ids: [ again.id, @card.id ])
    [ "Coffee", "Lunch" ].each { |name| spend(account: again, amount: 10, name: name) }
    spend(account: again, amount: 10, name: "New")

    assert_equal({ posted: 1, blocked: 0 }, send_books.slice(:posted, :blocked))
    assert_equal %w[Coffee Lunch New], @company.of("Purchase").map { |purchase| purchase["Line"].first["Description"] }.sort
    assert_empty changed
  end

  test "an entry made anew under another name is held back" do
    entry = spend(amount: 10, name: "Lunch")
    send_books
    entry.destroy!
    spend(amount: 10, name: "LUNCH LTD 123")

    assert_held_back 1
  end

  test "a card payment sent from the card's side is not disputed once the bank is sent too" do
    @connection.update!(account_ids: [ @card.id ])
    create_transfer(from_account: @checking, to_account: @card, amount: 75, date: @day)
    send_books
    @connection.update!(account_ids: [ @card.id, @checking.id ])

    assert_equal({ posted: 0, blocked: 0 }, send_books.slice(:posted, :blocked))
    assert_empty changed
  end

  test "what the user marked as corrected is reported again only for a new change" do
    entry = spend(amount: 10)
    send_books
    entry.update!(amount: 11)
    send_books
    @connection.postings.sole.corrected!

    send_books
    assert_empty changed

    entry.update!(amount: 12)
    send_books
    assert_equal 1, changed.size
  end

  test "what still needs a decision waits, and is counted" do
    create_transaction(account: @checking, name: "Mystery", amount: 5, date: @day)
    create_transaction(account: @checking, name: "Abroad", amount: 5, date: @day, currency: "EUR", category: @food)
    out = spend(account: @checking, amount: 75)
    inflow = spend(account: @card, amount: -75)
    Transfer.create!(outflow_transaction: out.entryable, inflow_transaction: inflow.entryable, status: "pending", amount: 75)
    spend(amount: 5, name: "Hold").entryable.update!(extra: { "plaid" => { "pending" => true } })
    spend(amount: 5, name: "Too early", date: Date.new(2020, 2, 29))
    spend(amount: 5, name: "Left out", excluded: true)

    assert_equal({ posted: 0, failed: 0, blocked: 0, uncategorized: 1, unconfirmed_transfer: 2, foreign_currency: 1 }, send_books)
    assert_empty @company.requests
  end

  test "transactions without a category can be sent to the uncategorized accounts" do
    @connection.update!(send_uncategorized: true)
    create_transaction(account: @checking, name: "Out", amount: 5, date: @day)
    create_transaction(account: @checking, name: "In", amount: -5, date: @day)

    assert_equal 2, send_books[:posted]
    assert_equal [ "Expense", "Income" ], [ "Uncategorized Expense", "Uncategorized Income" ].map { |name| @company.chart.find { |row| row["Name"] == name }["AccountType"] }
  end

  test "an account the member cannot open is never named" do
    private_account = @family.accounts.create!(name: "Admin only", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_admin))
    own = @family.accounts.create!(name: "Mine", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_member))
    private_account.account_shares.destroy_all
    create_transfer(from_account: own, to_account: private_account, amount: 75, date: @day)
    @connection.destroy!
    @connection = quickbooks_connection(user: users(:family_member), accounts: [ own, private_account ])

    assert_equal 1, send_books[:posted]
    assert_equal [ "Checking", "Transfers", "Mine" ].sort, @company.chart.map { |row| row["Name"] }.sort
    assert_no_match(/Admin only/, @company.requests.to_json)
  end

  test "names the currency once the company uses several" do
    spend(amount: 10)
    @company.multicurrency = true

    send_books

    # An account's own currency is read-only in the API.
    assert_equal({ "Account" => nil, "Purchase" => { "value" => "USD" } }, @company.requests.to_h { |resource, _, body| [ resource, body["CurrencyRef"] ] })
  end

  test "nothing dated after today is sent" do
    spend(amount: 10, date: Date.current + 1)

    assert_equal 0, send_books[:posted]
  end

  test "a cancelled run stops before the next transaction" do
    spend(amount: 10)

    assert_equal 0, Quickbooks::Poster.new(@connection, cancelled: -> { true }).post[:posted]
    assert_empty @company.requests
  end

  private
    def spend(amount:, account: @checking, name: "Lunch", date: @day, **attributes)
      create_transaction(account: account, name: name, amount: amount, date: date, category: @food, **attributes)
    end

    def split(entry, *amounts)
      entry.reload.split!(amounts.map.with_index { |amount, index| { name: "Part #{index}", amount: amount, category_id: @food.id } })
    end

    def match(outflow, inflow)
      Transfer.create!(outflow_transaction: outflow.entryable, inflow_transaction: inflow.entryable, status: "confirmed", amount: outflow.amount)
    end

    def unmatch(transfer)
      legs = [ transfer.outflow_transaction, transfer.inflow_transaction ]
      transfer.destroy!
      legs.map { |leg| leg.reload.tap { |transaction| transaction.update!(kind: "standard", category: @food) }.entry }
    end

    def changed
      @connection.postings.changed_since.pluck(:description)
    end

    def assert_held_back(count)
      created = @company.created.size
      assert_equal({ posted: 0, blocked: count }, send_books.slice(:posted, :blocked))
      assert_equal created, @company.created.size
    end

    def booked_from(account)
      id = @connection.ledger_accounts.find_by!(source_key: "account:#{account.id}").remote_id
      @company.of("Purchase").select { |purchase| purchase.dig("AccountRef", "value") == id }.sum { |purchase| purchase["Line"].first["Amount"] }
    end

    def send_books
      @connection.reload.refresh_company!
      Quickbooks::Poster.new(@connection).post
    end
end
