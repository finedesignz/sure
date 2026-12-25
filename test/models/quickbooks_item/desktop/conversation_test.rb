require "test_helper"

class QuickbooksItem::Desktop::ConversationTest < ActiveSupport::TestCase
  include QuickbooksDesktopTestHelper

  setup do
    @item = create_desktop_item
    @quickbooks = FakeQuickbooks.new
  end

  test "a whole session adds the accounts and posts each transaction once" do
    create_settled_transaction(amount: 12.34, name: "Office chairs")
    create_settled_transaction(amount: -500, name: "Payment", category: categories(:income))
    create_settled_transaction(account: accounts(:credit_card), amount: 20, name: "Fuel")
    create_settled_transfer

    assert_equal 100, run_session(@quickbooks)

    assert_equal %w[CheckAddRq CreditCardChargeAddRq DepositAddRq JournalEntryAddRq], @quickbooks.transactions.map(&:name).sort
    assert_equal({ "sent" => 4 }, @item.postings.group(:status).count)
    assert_equal %w[Check CreditCardCharge Deposit JournalEntry], @item.postings.pluck(:remote_type).sort
    assert_equal "Bank", @quickbooks.accounts["Checking Account"]
    assert_equal "Expense", @quickbooks.accounts["Food & Drink"]
    @item.reload
    assert_equal [ "Rock Castle Construction", "rock castle construction", COMPANY_FILE ], [ @item.name, @item.company_key, @item.company_file ]
    assert_nil @item.web_connector_session

    assert_equal "none", authenticate.last
  end

  test "names the previous message set as answered" do
    2.times { |index| create_settled_transaction(name: "Transaction #{index}") }

    run_session(@quickbooks)

    first, second = @quickbooks.requests.grep(/newMessageSetID/)
    id = first[/newMessageSetID="(\h{20})"/, 1]
    assert_no_match(/oldMessageSetID/, first)
    assert_includes second, %(oldMessageSetID="#{id}")
  end

  test "uses accounts QuickBooks already has, whatever the case" do
    create_settled_transaction
    @quickbooks.accounts.merge!("CHECKING ACCOUNT" => "Bank", "Food & Drink" => "Equity")

    run_session(@quickbooks)

    assert_empty @quickbooks.requests.grep(/AccountAdd/)
    assert_equal "ID-CHECKING ACCOUNT", @item.mappings.find_by!(kind: "bank", enabled: true).remote_id
  end

  test "adds a parent before its sub-account, both of one type" do
    create_settled_transaction(category: categories(:subcategory))
    name = @item.chart.for_category(categories(:subcategory)).remote_name

    run_session(@quickbooks)

    added = @quickbooks.accounts.keys.select { |account| name.start_with?(account) }
    assert_equal [ name.split(":").first, name ], added
  end

  test "holds back an account of another kind, and sends nothing" do
    create_settled_transaction
    @quickbooks.accounts["Checking Account"] = "Expense"

    run_session(@quickbooks)

    assert_empty @quickbooks.transactions
    assert_held_back "is an account of type Expense"
  end

  test "holds back a category that points at a bank account" do
    create_settled_transaction
    @quickbooks.accounts["Food & Drink"] = "Bank"

    run_session(@quickbooks)

    assert_empty @quickbooks.transactions
    assert_held_back "can't hold a category"
  end

  test "holds back an inactive account" do
    create_settled_transaction
    ticket = sign_in_web_connector
    next_request(ticket, host_answer: company_answer)
    answer(ticket, result_answer("AccountQuery", content: account_ret("Checking Account", "Bank", active: false) + account_ret("Food &amp; Drink", "Expense")))

    assert_match "HostQueryRq", next_request(ticket)
    assert_held_back "is inactive"
  end

  test "an account QuickBooks won't add holds back only what needs it" do
    failures = [
      [ result_answer("AccountAdd", code: 3260, message: "Insufficient permission"), "" ],
      [ result_answer("AccountAdd", code: 1000, message: "Internal error"), "" ],
      [ result_answer("DepositAdd"), "" ], [ "", "0x80040400" ], [ "", "0x8004041A" ]
    ]
    create_settled_transaction(name: "Stuck", date: 9.days.ago.to_date)
    @quickbooks.accounts.merge!("Checking Account" => "Bank", "Income" => "Income")

    failures.each_with_index do |(response, hresult), index|
      create_settled_transaction(name: "Fine #{index}", amount: -5, category: categories(:income))
      ticket = sign_in_web_connector
      request = next_request(ticket, host_answer: company_answer)
      progress = 0
      until progress == 100
        progress = request.include?("AccountAddRq") ? answer(ticket, response, hresult: hresult) : answer(ticket, @quickbooks.process(request))
        assert_not_equal(-1, progress)
        request = next_request(ticket) unless progress == 100
      end
      close(ticket)
    end

    assert_equal %w[DepositAddRq], @quickbooks.transactions.map(&:name).uniq
    assert_equal 5, @item.postings.sent.count
    assert_held_back "Food & Drink"
  end

  test "after a lost answer, repeats the same bytes and posts nothing twice" do
    create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    close(ticket)

    posting = @item.postings.sole
    assert_equal [ "sending", "no_answer", 1 ], [ posting.status, posting.error_code, posting.attempts ]

    create_settled_transaction(name: "Newer", date: 6.days.ago.to_date)
    assert_equal "none", authenticate.last, "nothing goes before the unanswered posting"

    travel 10.minutes do
      _, repeated = reach_posting(@quickbooks)
      assert_equal request, repeated
      assert_equal 100, run_after_restart
    end
    assert_equal 2, @quickbooks.transactions.size
    assert_equal [ 2, 0 ], [ @item.postings.sent.count, @item.postings.where.not(status: "sent").count ]
  end

  test "a repeated answer without the transaction still confirms it" do
    create_settled_transaction
    ticket, = reach_posting

    assert_equal 100, answer(ticket, file_fixture("quickbooks/check_replayed.xml").read)

    posting = @item.postings.sole
    assert_equal [ "sent", "Check", nil ], [ posting.status, posting.remote_type, posting.remote_id ]
  end

  test "keeps QuickBooks' id of the transaction" do
    create_settled_transaction
    ticket, = reach_posting

    answer(ticket, file_fixture("quickbooks/check_added.xml").read)

    assert_equal "1A2B-1071531489", @item.postings.sole.remote_id
  end

  test "a refusal is final and the session goes on" do
    2.times { |index| create_settled_transaction(name: "Transaction #{index}") }
    ticket, = reach_posting

    assert_includes 1..99, answer(ticket, result_answer("CheckAdd", code: 3171, message: "The books are closed"))

    rejected = @item.postings.rejected.sole
    assert_equal [ "3171", "The books are closed" ], [ rejected.error_code, rejected.error_message ]
    assert_match "CheckAddRq", next_request(ticket)
  end

  test "looks an account up again when QuickBooks no longer has it" do
    create_settled_transaction
    ticket, = reach_posting
    answer(ticket, result_answer("CheckAdd", code: 3120, message: "Object not found"))

    assert @item.postings.sole.rejected?
    assert_empty @item.mappings.where.not(remote_id: nil)
  end

  test "a record in use holds back its category until the next session" do
    create_settled_transaction
    create_settled_transaction(name: "Payment", amount: -5, category: categories(:income))
    ticket, request = reach_posting

    assert_includes 1..99, answer(ticket, result_answer("CheckAdd", code: 3175, message: "The list is in use"))
    assert_match "AccountQueryRq", next_request(ticket)
    assert_held_back "The list is in use"
    close(ticket)

    _, again = reach_posting
    assert_match "CheckAddRq", again
    assert_not_equal request[/newMessageSetID="(\h+)"/, 1], again[/newMessageSetID="(\h+)"/, 1]
  end

  test "an unclear answer never counts as a refusal" do
    create_settled_transaction
    unclear = {
      file_fixture("quickbooks/checksum_differs.xml").read => "9001",
      result_answer("CheckAdd", code: 3231, message: "The request has not been processed") => "3231",
      result_answer("CheckAdd", code: 1000, message: "Internal error") => "1000",
      result_answer("DepositAdd") => "unclear_answer",
      "<QBXML>" => "unclear_answer"
    }

    unclear.each_with_index do |(response, code), index|
      travel_to((index + 1).days.from_now) do
        ticket, = reach_posting
        assert_equal(-1, answer(ticket, response))
        assert_equal [ "sending", code ], @item.postings.sole.then { |posting| [ posting.status, posting.error_code ] }
        close(ticket)
      end
    end
    assert_equal 5, @item.postings.sole.attempts
  end

  test "a request QuickBooks could not read was not stored" do
    create_settled_transaction
    ticket, = reach_posting

    assert_equal 100, answer(ticket, "", hresult: "0x80040400", message: "QuickBooks found an error when parsing the provided XML text stream.")
    assert_equal [ "rejected", "0x80040400" ], @item.postings.sole.then { |posting| [ posting.status, posting.error_code ] }
  end

  test "any other failure to reach QuickBooks leaves the posting open" do
    create_settled_transaction
    ticket, = reach_posting

    assert_equal(-1, answer(ticket, "", hresult: "0x80040408", message: "Could not start QuickBooks."))
    assert_equal [ "sending", "0x80040408" ], @item.postings.sole.then { |posting| [ posting.status, posting.error_code ] }
    assert_match "Could not start QuickBooks", last_error(ticket)
    assert_equal "", next_request(ticket)
  end

  test "a failure while looking up accounts sends nothing" do
    create_settled_transaction
    ticket = sign_in_web_connector
    next_request(ticket, host_answer: company_answer)

    assert_equal(-1, answer(ticket, "", hresult: "0x80040408", message: "Could not start QuickBooks."))
    assert_empty @item.postings, "the claim is given back"
    close(ticket)

    assert_equal 100, run_session(@quickbooks)
    assert_equal 1, @quickbooks.transactions.size
  end

  test "refuses to write to another company" do
    create_settled_transaction
    @item.update!(name: "Rock Castle Construction", company_key: "rock castle construction", company_file: COMPANY_FILE)
    ticket = sign_in_web_connector

    # The connection asks QuickBooks itself before it gives up.
    request = next_request(ticket, host_answer: company_answer(name: "Other Company"), company_file: 'C:\Books\other.qbw')
    assert_match "CompanyQueryRq", request
    assert_equal(-1, answer(ticket, company_answer(name: "Other Company")))

    assert_match(/"Other Company" is open.*"Rock Castle Construction"/, last_error(ticket))
    assert_empty @item.postings
    assert_equal "sync_failed", @item.logs.recent.first.event
  end

  test "knows a moved file and a renamed company by its stamp" do
    @item.update!(company_key: "rock castle construction", company_file: 'D:\Old\books.qbw')
    create_settled_transaction

    run_session(@quickbooks, host_answer: company_answer(stamp: @item.web_connector_file_id))
    assert_equal COMPANY_FILE, @item.reload.company_file

    create_settled_transaction(name: "Another")
    run_session(@quickbooks, host_answer: company_answer(name: "New Name", stamp: @item.web_connector_file_id))
    assert_equal "New Name", @item.reload.name
    assert_equal 2, @quickbooks.transactions.size
  end

  test "a claim released meanwhile is not sent" do
    create_settled_transaction
    ticket = sign_in_web_connector
    next_request(ticket, host_answer: company_answer)
    answer(ticket, result_answer("AccountQuery", content: account_ret("Checking Account", "Bank") + account_ret("Food &amp; Drink", "Expense")))
    QuickbooksItem::Outbox.any_instance.stubs(:attempt!).raises(ActiveRecord::RecordNotFound).then.returns("again")

    assert_equal "again", next_request(ticket)
  end

  test "a retried posting is repeated as it was, even in a period closed since" do
    entry = create_settled_transaction
    _, request = reach_posting
    @item.web_connector_session.finish!
    @item.outbox.retry!(@item.postings.sole)

    _, repeated = reach_posting(host_answer: company_answer(closing_date: entry.date))
    assert_equal request, repeated
  end

  test "connecting a company again picks up its earlier connection" do
    entry = create_settled_transaction
    run_session(@quickbooks)
    earlier = @item.reload
    earlier.disconnect!

    @item = create_desktop_item
    assert_equal 100, run_session(@quickbooks)

    assert_equal earlier, @item = QuickbooksItem.desktop.sole
    assert @item.connected?
    assert_not @item.sending_enabled?
    assert_equal entry.id, @item.posting_entries.sole.entry_id
    @item.update!(sending_enabled: true)
    assert_equal "none", authenticate.last
    assert_equal 1, @quickbooks.transactions.size
  end

  test "takes over the connection of a member who left" do
    create_quickbooks_item(edition: "desktop", company_key: "rock castle construction", user: users(:family_member), accounts: [])
    users(:family_member).update_columns(active: false)

    run_session(@quickbooks)

    item = QuickbooksItem.desktop.sole
    assert_equal [ users(:family_admin), false ], [ item.user, item.sending_enabled ]
    assert_empty item.mappings.accounts.enabled
  end

  test "two connections never send to one company" do
    create_settled_transaction
    create_quickbooks_item(edition: "desktop", company_key: "rock castle construction", user: users(:family_member), accounts: [])
    ticket = sign_in_web_connector

    assert_equal "", next_request(ticket, host_answer: company_answer)
    assert_match "already has another connection", last_error(ticket)
    assert_empty @item.postings
  end

  test "turns down a posting in a closed period before it leaves" do
    entry = create_settled_transaction
    ticket = sign_in_web_connector

    assert_match "HostQueryRq", next_request(ticket, host_answer: company_answer(closing_date: entry.date))
    assert_equal 100, answer(ticket, result_answer("HostQuery"))

    posting = @item.postings.sole
    assert_equal [ "rejected", "closing_date", nil ], [ posting.status, posting.error_code, posting.request_body ]
  end

  test "takes the home currency from a company with several" do
    create_settled_transaction
    ticket = sign_in_web_connector
    assert_match "<FullName>US Dollar</FullName>", next_request(ticket, host_answer: company_answer(home_currency: "US Dollar"))
    answer(ticket, result_answer("CurrencyQuery", content: "<CurrencyRet><Name>US Dollar</Name><CurrencyCode>USD</CurrencyCode></CurrencyRet>"))
    assert_equal "USD", @item.reload.home_currency

    assert_match "AccountQueryRq", next_request(ticket)
    answer(ticket, result_answer("AccountQuery", content: account_ret("Checking Account", "Bank", currency: "Euro") + account_ret("Food &amp; Drink", "Expense")))
    next_request(ticket)
    assert_held_back "is kept in Euro"
  end

  test "asks for the company itself when the Web Connector passed nothing on" do
    ticket = sign_in_web_connector
    assert_match "PreferencesQueryRq", next_request(ticket)
    assert_equal(-1, answer(ticket, result_answer("CompanyQuery", code: 3260, message: "Insufficient permission")))
    assert_match "did not say which company", last_error(ticket)
  end

  test "refuses a QuickBooks that is too old" do
    ticket = sign_in_web_connector

    assert_equal "", next_request(ticket, host_answer: company_answer, version: 12)
    assert_match "2014", last_error(ticket)
  end

  test "meets the company while paused, but sends nothing" do
    create_settled_transaction
    @item.update!(sending_enabled: false)

    assert_equal 100, run_session(@quickbooks)

    assert_equal "Rock Castle Construction", @item.reload.name
    assert_empty @item.postings
    assert_equal "none", authenticate.last
  end

  test "stops when the member switches sending off" do
    2.times { |index| create_settled_transaction(name: "Transaction #{index}") }
    ticket, request = reach_posting(@quickbooks)
    @item.update!(sending_enabled: false)

    assert_equal 100, answer(ticket, @quickbooks.process(request))
    assert_equal 1, @item.postings.count
  end

  test "ends after a fair share of postings" do
    stub_const(QuickbooksItem::Desktop::Conversation, :POSTINGS_PER_SESSION, 1) do
      2.times { |index| create_settled_transaction(name: "Transaction #{index}") }

      run_session(@quickbooks)
      assert_equal 1, @item.postings.sent.count
      run_session(@quickbooks)
      assert_equal 2, @item.postings.sent.count
    end
  end

  test "a new sign-in ends the session before it" do
    create_settled_transaction
    old_ticket, = reach_posting
    assert_equal "none", authenticate.last

    assert_equal(-1, answer(old_ticket, file_fixture("quickbooks/check_added.xml").read))
    assert_equal "", next_request(old_ticket)
    assert @item.postings.sole.sending?
  end

  test "of two sign-ins at the same moment, one is told to wait" do
    sign_in_web_connector
    # What the second one sees when both looked before either wrote.
    QuickbooksItem.any_instance.stubs(:web_connector_session).returns(nil)

    assert_equal "busy", authenticate.last
    assert_equal 1, QuickbooksWebConnectorSession.count
  end

  test "tickets run out" do
    ticket = sign_in_web_connector

    travel QuickbooksWebConnectorSession::LIFETIME + 1.minute do
      assert_equal "", next_request(ticket, host_answer: company_answer)
      assert_match "over", last_error(ticket)
      assert_equal "OK", close(ticket)
    end
  end

  test "an answer nobody asked for changes nothing" do
    create_settled_transaction
    ticket = sign_in_web_connector

    assert_equal(-1, answer(ticket, file_fixture("quickbooks/check_added.xml").read))
    assert_empty @item.postings
  end

  test "logs why QuickBooks could not be opened, once" do
    2.times do
      ticket = sign_in_web_connector
      assert_equal "done", service.call("connectionError", { "ticket" => ticket, "hresult" => "0x80040408", "message" => "Could not start QuickBooks." })
    end

    assert_equal 1, @item.logs.where(event: "sync_failed").count
  end

  private
    def assert_held_back(problem)
      assert_match problem, @item.mappings.where.not(problem: nil).sole.problem
      assert_empty @item.postings.rejected
      assert_equal 1, @item.reload.planner.waiting[:account_problem]
    end

    # Carries on after reach_posting left a session open.
    def run_after_restart
      travel 1.hour
      run_session(@quickbooks)
    end
end
