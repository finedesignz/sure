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
      until progress.in?([ 100, -1 ])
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

  test "finds a posting whose answer was lost, even after QuickBooks forgot the request" do
    entry = create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    @quickbooks.forget_message_sets
    close(ticket)

    posting = @item.postings.sole
    assert_equal [ "sending", "no_answer", 1 ], [ posting.status, posting.error_code, posting.attempts ]

    create_settled_transaction(name: "Newer", date: entry.date)
    assert_equal "none", authenticate.last, "nothing goes before the unanswered posting"

    travel(10.minutes) { assert_equal 100, run_session(@quickbooks) }

    assert_equal 2, @quickbooks.transactions.size
    assert_equal [ "sent", "Check", "T1" ], posting.reload.then { |found| [ found.status, found.remote_type, found.remote_id ] }
    assert_equal 2, @item.postings.sent.count
  end

  test "repeats the same bytes when QuickBooks does not have the posting" do
    entry = create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    close(ticket)

    travel 10.minutes do
      _, repeated = reach_posting(@quickbooks)

      assert_equal request, repeated
      query, changed = @quickbooks.requests.last(2)
      assert_match "<CheckQueryRq", query
      assert_match "<ModifiedDateRangeFilter>", changed
      assert_includes query, "<FromTxnDate>#{(entry.date - 31).iso8601}</FromTxnDate><ToTxnDate>#{(entry.date + 31).iso8601}</ToTxnDate>"
      assert_equal 2, @item.postings.sole.attempts
    end
  end

  test "a transaction that could be the lost one, edited, is for the member to judge" do
    create_settled_transaction(amount: 30)
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    @quickbooks.forget_message_sets
    close(ticket)
    @quickbooks.transactions.sole.xpath(".//Memo").each { |memo| memo.content = "Tidied by the bookkeeper" }

    travel(10.minutes) { assert_equal 100, run_session(@quickbooks) }

    assert_equal 1, @quickbooks.transactions.size
    assert_equal [ @item.postings.sole ], @item.postings.needs_attention
  end

  test "finds a lost transaction whose date was corrected" do
    entry = create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    @quickbooks.forget_message_sets
    close(ticket)
    @quickbooks.transactions.sole.at_xpath(".//TxnDate").content = (entry.date - 9).iso8601

    travel(10.minutes) { run_session(@quickbooks) }
    assert_equal 1, @quickbooks.transactions.size
    assert @item.postings.sole.sent?
  end

  test "sends a transaction edited while its accounts were looked up as it is now" do
    entry = create_settled_transaction(amount: 100)
    ticket = sign_in_web_connector
    request = next_request(ticket, host_answer: company_answer)
    entry.update!(amount: 200)
    finish_session(ticket, request)

    assert_equal "200.00", @quickbooks.transactions.sole.at_xpath(".//Amount").text
  end

  test "a purchase just like one QuickBooks confirmed is still repeated" do
    create_settled_transaction(name: "First", amount: 30)
    run_session(@quickbooks)
    @quickbooks.transactions.sole.xpath(".//Memo").each { |memo| memo.content = "Tidied by the bookkeeper" }
    create_settled_transaction(name: "Second", amount: 30)
    ticket, = reach_posting(@quickbooks)
    close(ticket)

    travel(10.minutes) { run_session(@quickbooks) }
    assert_equal 2, @item.postings.sent.count
    assert_equal 2, @quickbooks.transactions.size
  end

  test "drops a posting the member settles while QuickBooks looks for it" do
    create_settled_transaction
    ticket, = reach_posting(@quickbooks)
    close(ticket)

    travel 10.minutes do
      ticket = sign_in_web_connector
      request = next_request(ticket, host_answer: company_answer)
      assert_match "CheckQueryRq", request
      @item.outbox.settle!(@item.postings.sole)
      assert_equal 100, finish_session(ticket, request)
    end
    assert_empty @quickbooks.transactions
  end

  test "drops a posting the member settles right after the lookup" do
    create_settled_transaction
    ticket, = reach_posting(@quickbooks)
    close(ticket)

    travel 10.minutes do
      ticket = sign_in_web_connector
      answer(ticket, @quickbooks.process(next_request(ticket, host_answer: company_answer)))
      @item.outbox.settle!(@item.postings.sole)
      assert_equal 100, finish_session(ticket, next_request(ticket))
    end
    assert_empty @quickbooks.transactions
  end

  test "after a few days only the member has a request repeated" do
    create_settled_transaction
    ticket, = reach_posting(@quickbooks)
    close(ticket)

    travel 4.days do
      assert_equal 100, run_session(@quickbooks)
      posting = @item.postings.needs_attention.sole
      assert_empty @quickbooks.transactions

      @item.outbox.retry!(posting)
      run_session(@quickbooks)
      assert posting.reload.sent?
      assert_equal 1, @quickbooks.transactions.size
    end
  end

  test "an account switched off during the run is not sent" do
    create_settled_transaction
    ticket = authenticate.first
    request = next_request(ticket, host_answer: company_answer)
    assert_match "AccountQueryRq", request
    @item.update_settings({}, account_ids: [])
    progress = answer(ticket, @quickbooks.process(request))
    progress = answer(ticket, @quickbooks.process(next_request(ticket))) until progress.in?([ 100, -1 ])

    assert_empty @quickbooks.transactions
    assert_empty @item.postings
  end

  test "an account renamed at the last moment is looked up under its new name" do
    create_settled_transaction
    accounts = QuickbooksItem::Desktop::Accounts
    find = accounts.instance_method(:id_for)
    renamed = false
    accounts.define_method(:id_for) do |mapping|
      QuickbooksMapping.find(mapping.id).update!(remote_name: "Other Bank") if mapping.bank? && !renamed
      renamed ||= mapping.bank?
      find.bind_call(self, mapping)
    end

    run_session(@quickbooks)
    assert_includes @quickbooks.accounts.keys, "Other Bank"
    assert_equal "ID-Other Bank", @quickbooks.transactions.sole.at_xpath(".//AccountRef/ListID").text
  ensure
    accounts.define_method(:id_for, find)
  end

  test "a missing permission is tried again once a day" do
    create_settled_transaction
    ticket, = reach_posting(@quickbooks)
    answer(ticket, result_answer("CheckAdd", code: 3260, message: "Insufficient permission"))
    close(ticket)

    travel(2.hours) { assert_equal "none", authenticate.last }
    travel(25.hours) { assert_equal "", authenticate.last }
  end

  test "sends nothing again unless QuickBooks says it does not have it" do
    create_settled_transaction
    close(reach_posting.first)
    answers = [
      result_answer("CheckQuery", code: 3260, message: "Insufficient permission"),
      result_answer("CheckQuery", code: 1, severity: "Info", request_id: "another"),
      result_answer("DepositQuery"), "<QBXML>"
    ]

    answers.each_with_index do |response, index|
      travel_to(((index + 1) * 7).hours.from_now) do
        ticket = sign_in_web_connector
        assert_equal(-1, look_up(ticket, response))
        assert_equal "", next_request(ticket)
        close(ticket)
      end
    end
    travel_to 60.hours.from_now do
      ticket = sign_in_web_connector
      next_request(ticket, host_answer: company_answer)
      assert_equal(-1, answer(ticket, "", hresult: "0x80040400", message: "Parse error"))
    end

    assert_equal [ "sending", 6 ], @item.postings.sole.then { |posting| [ posting.status, posting.attempts ] }
  end

  test "does not repeat a posting whose account the member no longer sends" do
    create_settled_transaction
    close(reach_posting.first)
    @item.chart.for_account(accounts(:depository)).update!(enabled: false)

    travel(10.minutes) { assert_equal 100, run_session(@quickbooks) }

    assert_empty @quickbooks.transactions
    assert_equal [ "sending", "parked" ], @item.postings.sole.then { |posting| [ posting.status, posting.error_code ] }

    create_settled_transaction(name: "Later", account: accounts(:credit_card))
    travel(20.minutes) { run_session(@quickbooks) }
    assert_equal %w[CreditCardChargeAddRq], @quickbooks.transactions.map(&:name), "a parked posting holds up nothing"
  end

  test "still finds a posting whose account the member no longer sends" do
    create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    close(ticket)
    @item.chart.for_account(accounts(:depository)).update!(enabled: false)

    travel(10.minutes) { run_session(@quickbooks) }

    assert @item.postings.sole.sent?
  end

  test "an unreadable repeat says nothing about the first sending" do
    create_settled_transaction
    close(reach_posting.first)

    travel 10.minutes do
      ticket, = reach_posting
      assert_equal(-1, answer(ticket, "", hresult: "0x80040400", message: "Parse error"))
      assert @item.postings.sole.sending?
    end
  end

  test "an answer about another posting settles nothing" do
    create_settled_transaction
    late = [
      result_answer("CheckAdd", request_id: "another", content: "<CheckRet><TxnID>9</TxnID></CheckRet>"),
      result_answer("CheckAdd", code: 3171, message: "Closed", request_id: "another"),
      result_answer("CheckAdd").sub(/requestID="\h+"/, ""),
      result_answer("CheckAdd").sub("<QBXMLMsgsRs", '<QBXMLMsgsRs newMessageSetID="another"')
    ]

    late.each_with_index do |response, index|
      response = response.gsub("0" * 20) { @item.postings.sole.request_id }
      travel_to(((index + 1) * 7).hours.from_now) do
        ticket, = reach_posting
        assert_equal(-1, answer(ticket, response))
        assert @item.postings.sole.sending?
        close(ticket)
      end
    end
  end

  test "lets QuickBooks forget only what was sent once" do
    3.times { |index| create_settled_transaction(name: "Transaction #{index}", date: (9 - index).days.ago.to_date) }
    ticket, first = reach_posting(@quickbooks)
    close(ticket)

    travel(10.minutes) { run_session(@quickbooks) }

    sent = @quickbooks.requests.grep(/newMessageSetID/)
    assert_equal first, sent.first
    assert_no_match(/oldMessageSetID/, sent.second)
    assert_includes sent.third, %(oldMessageSetID="#{sent.second[/newMessageSetID="(\h+)"/, 1]}")
  end

  # The first sending was stored, then edited in QuickBooks, so it isn't found.
  [ 3171, 3175 ].each do |code|
    test "a repeat refused with #{code} never frees what the first sending may have stored" do
      create_settled_transaction
      ticket, request = reach_posting(@quickbooks)
      @quickbooks.process(request)
      close(ticket)
      @quickbooks.transactions.sole.xpath(".//Memo").each { |memo| memo.content = "Tidied by the bookkeeper" }
      @quickbooks.transactions.sole.at_xpath(".//Amount").content = "99.00"
      posting = @item.postings.sole
      @item.outbox.retry!(posting)

      travel 10.minutes do
        ticket, = reach_posting(@quickbooks)
        answer(ticket, result_answer("CheckAdd", code: code, message: "Refused"))
        close(ticket)
      end

      assert posting.reload.sending?
      assert_equal QuickbooksItem::Outbox::REPEAT_REFUSED, posting.error_code
      travel(2.days) { run_session(@quickbooks) }
      assert_equal 1, @quickbooks.transactions.size
      assert_equal [ posting ], @item.postings.reload.to_a
    end
  end

  test "finds a lost transaction moved far from its date" do
    entry = create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    @quickbooks.forget_message_sets
    close(ticket)
    @quickbooks.transactions.sole.at_xpath(".//TxnDate").content = (entry.date - 90).iso8601

    travel(10.minutes) { assert_equal 100, run_session(@quickbooks) }

    assert_equal 1, @quickbooks.transactions.size
    assert @item.postings.sole.sent?
    assert_match "<ModifiedDateRangeFilter>", @quickbooks.requests.last
  end

  test "leaves a lost transaction to the member when it may have been moved and retagged" do
    entry = create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    @quickbooks.process(request)
    @quickbooks.forget_message_sets
    close(ticket)
    stored = @quickbooks.transactions.sole
    stored.xpath(".//Memo").each { |memo| memo.content = "Tidied by the bookkeeper" }
    stored.at_xpath(".//TxnDate").content = (entry.date - 90).iso8601

    travel(10.minutes) { run_session(@quickbooks) }

    assert_equal 1, @quickbooks.transactions.size
    assert_equal [ @item.postings.sole ], @item.postings.needs_attention
  end

  [ "Expense", "Income", "CostOfGoodsSold" ].each do |type|
    test "posts no transfer against an account of type #{type}" do
      quickbooks = FakeQuickbooks.new("Transfers" => type)
      create_settled_transaction(category: nil).entryable.update!(kind: "funds_movement")

      run_session(quickbooks)

      assert_empty quickbooks.transactions
      assert_match "Transfers", @item.mappings.where.not(problem: nil).sole.problem
    end
  end

  test "reports an unanswered posting to the support log" do
    create_settled_transaction
    ticket, = reach_posting(@quickbooks)

    answer(ticket, "", hresult: "0x80040408", message: "Could not start QuickBooks.")

    assert_equal 1, DebugLogEntry.where(provider_key: "quickbooks", family: @item.family).count
  end

  test "reads a long search in pages" do
    create_settled_transaction
    ticket, request = reach_posting(@quickbooks)
    close(ticket)
    3.times { @quickbooks.process(request.sub(/ newMessageSetID="\h+"/, "").gsub(/\[Sure \h+\]/, "")) }
    @quickbooks.process(request)
    @quickbooks.forget_message_sets
    @quickbooks.page_size = 2

    travel(10.minutes) { assert_equal 100, run_session(@quickbooks) }

    assert_equal 4, @quickbooks.transactions.size
    assert @item.postings.sole.sent?
    assert_match 'iterator="Continue"', @quickbooks.requests.last
  end

  test "a repeated answer without the transaction still confirms it" do
    create_settled_transaction
    ticket, = reach_posting

    assert_equal 100, answer(ticket, posting_answer("check_replayed"))

    posting = @item.postings.sole
    assert_equal [ "sent", "Check", nil ], [ posting.status, posting.remote_type, posting.remote_id ]
  end

  test "keeps QuickBooks' id of the transaction" do
    create_settled_transaction
    ticket, = reach_posting

    answer(ticket, posting_answer("check_added"))

    assert_equal "1A2B-1071531489", @item.postings.sole.remote_id
  end

  test "an error that names a transaction settles nothing" do
    create_settled_transaction
    ticket, = reach_posting(@quickbooks)
    answer(ticket, result_answer("CheckAdd", code: 3231, message: "Not processed", content: "<CheckRet><TxnID>9</TxnID></CheckRet>"))

    assert @item.postings.sole.sending?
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

  test "looks it up again in the same run too" do
    2.times { create_settled_transaction }
    ticket, = reach_posting
    answer(ticket, result_answer("CheckAdd", code: 3120, message: "Object not found"))

    assert_match "AccountQueryRq", next_request(ticket)
  end

  test "a joining member's transactions stay sent although the company was renamed meanwhile" do
    qb = FakeQuickbooks.new
    member = User.create!(family: families(:empty), email: "joining@example.com", password: "Password1!x", first_name: "J", role: "admin")
    account = families(:empty).accounts.create!(name: "Shop checking", owner: member, balance: 0, currency: "USD", accountable: Depository.new)
    @item = create_desktop_item(family: families(:empty), user: member, accounts: [ account ], send_uncategorized: true)
    create_settled_transaction(account: account, category: nil)
    run_session(qb)
    assert_equal 1, qb.transactions.size

    @item = create_desktop_item(send_uncategorized: true)
    run_session(qb, host_answer: company_answer(name: "Rock Castle LLC"))
    member.transfer_to_family!(families(:dylan_family), role: "member")
    account.reload.account_shares.find_or_create_by!(user: users(:family_admin)) { |share| share.permission = "full_control" }
    @item = QuickbooksItem.find(@item.id)
    @item.chart.for_account(account).update!(enabled: true)
    Entry.where(account: account).update_all(date: 5.days.ago.to_date) # the helper re-dates earlier entries

    assert_equal 0, @item.planner.ready_count
    QuickbooksItem.where.not(id: @item.id).update_all("company_file = REPLACE(company_file, '\\', '/')")
    assert_equal 0, QuickbooksItem.find(@item.id).planner.ready_count
  end

  test "a record in use holds back one of the accounts until the next session" do
    create_settled_transaction
    ticket, request = reach_posting

    assert_equal 100, answer(ticket, result_answer("CheckAdd", code: 3175, message: "The list is in use"))
    assert_held_back "The list is in use"
    close(ticket)

    travel 2.hours
    _, again = reach_posting
    assert_match "CheckAddRq", again
    assert_not_equal request[/newMessageSetID="(\h+)"/, 1], again[/newMessageSetID="(\h+)"/, 1]
  end

  test "an unclear answer never counts as a refusal" do
    create_settled_transaction
    unclear = {
      -> { posting_answer("checksum_differs") } => "9001",
      -> { result_answer("CheckAdd", code: 3231, message: "The request has not been processed") } => "3231",
      -> { result_answer("CheckAdd", code: 1000, message: "Internal error") } => "1000",
      -> { result_answer("DepositAdd") } => "unclear_answer",
      -> { "<QBXML>" } => "unclear_answer"
    }

    unclear.each_with_index do |(response, code), index|
      travel_to(((index + 1) * 7).hours.from_now) do
        ticket, = reach_posting
        assert_equal(-1, answer(ticket, response.call))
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

    assert_equal "", next_request(ticket, host_answer: company_answer(name: "Other Company"), company_file: 'C:\Books\other.qbw')
    assert_match(/found "Other Company" at C:.*belongs to "Rock Castle Construction"/, last_error(ticket))
    assert_empty @item.postings
    assert_equal "sync_failed", @item.logs.recent.first.event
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
    create_quickbooks_item(edition: "desktop", company_key: "rock castle construction", company_file: COMPANY_FILE, user: users(:family_member), accounts: [])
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
    assert_match "may be connected in Sure already", last_error(ticket)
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

  test "stops when the closing date can't be read" do
    create_settled_transaction
    ticket = sign_in_web_connector

    assert_equal "", next_request(ticket, host_answer: company_answer.sub("2020-12-31", "2020-13-45"))
    assert_match "2020-13-45", last_error(ticket)
    assert_empty @item.postings
  end

  test "holds back a transfer between two accounts that are one in QuickBooks" do
    savings = @item.family.accounts.create!(name: "Savings", balance: 0, currency: "USD", owner: @item.user, accountable: Depository.new)
    @item.chart.for_account(savings).update!(enabled: true, remote_name: "Checking Account")
    create_settled_transfer(to: savings)

    assert_equal 100, run_session(@quickbooks)

    assert_empty @quickbooks.transactions
    assert_held_back "Both sides of a transfer"
  end

  test "gives up on an account QuickBooks says it added but never finds" do
    create_settled_transaction
    ticket = sign_in_web_connector
    request = next_request(ticket, host_answer: company_answer)
    calls = 0
    until request.include?("HostQueryRq")
      assert_operator calls += 1, :<, 50, "asks forever"
      answer(ticket, request.include?("AccountAddRq") ? result_answer("AccountAdd") : result_answer("AccountQuery", code: 1, severity: "Info"))
      request = next_request(ticket)
    end

    assert_match "could not look up", @item.mappings.where.not(problem: nil).first.problem
  end

  test "a busy bank account does not keep a category from the other accounts for good" do
    create_settled_transaction(name: "Busy", date: 9.days.ago.to_date)
    create_settled_transaction(name: "Fuel", account: accounts(:credit_card), date: 2.days.ago.to_date)

    2.times do
      ticket, = reach_posting(@quickbooks)
      request = result_answer("CheckAdd", code: 3175, message: "In use")
      while answer(ticket, request) != 100
        request = @quickbooks.process(next_request(ticket))
      end
      close(ticket)
      travel 2.hours
    end

    assert_equal %w[CreditCardChargeAddRq], @quickbooks.transactions.map(&:name)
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

  test "disconnecting ends the run" do
    ticket = sign_in_web_connector
    QuickbooksItem.find(@item.id).disconnect!

    assert_equal "", next_request(ticket, host_answer: company_answer)
    assert_nil @item.reload.company_key
  end

  test "sending switched off right before a transaction leaves keeps it here" do
    create_settled_transaction
    outbox = QuickbooksItem::Outbox
    attempt = outbox.instance_method(:attempt!)
    outbox.define_method(:attempt!) do |posting, body|
      QuickbooksItem.find(posting.quickbooks_item_id).update!(sending_enabled: false)
      attempt.bind_call(self, posting, body)
    end

    run_session(@quickbooks)
    assert_empty @quickbooks.transactions
    assert_empty @item.postings
  ensure
    outbox.define_method(:attempt!, attempt)
  end

  test "holds back an account QuickBooks gives no id for" do
    create_settled_transaction
    ticket = sign_in_web_connector
    next_request(ticket, host_answer: company_answer)
    answer(ticket, result_answer("AccountQuery", content: %w[Checking\ Account Food\ &amp;\ Drink].map { |name| account_ret(name, "Bank", id: "") }.join))
    next_request(ticket)

    assert_match "did not say which account", @item.mappings.where.not(problem: nil).first.problem
  end

  test "a new sign-in ends the session before it" do
    create_settled_transaction
    old_ticket, = reach_posting
    assert_equal "none", authenticate.last

    assert_equal(-1, answer(old_ticket, posting_answer("check_added")))
    assert_equal "", next_request(old_ticket)
    assert @item.postings.sole.sending?
  end

  test "a password replaced during sign-in starts no run" do
    create_settled_transaction
    QuickbooksItem::Desktop::Conversation.stubs(:prepare).with { |item| QuickbooksItem.find(item.id).connect_web_connector! }

    assert_equal "nvu", authenticate.last
    assert_not QuickbooksWebConnectorSession.exists?
  end

  test "keeps the currency the member was shown" do
    run_session(@quickbooks)
    @item.family.update!(currency: "EUR")

    assert_equal "USD", QuickbooksItem.find(@item.id).currency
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

    assert_equal(-1, answer(ticket, posting_answer("check_added")))
    assert_empty @item.postings
  end

  test "logs why QuickBooks could not be opened, once" do
    2.times do
      ticket = sign_in_web_connector
      assert_equal "done", service.call("connectionError", { "ticket" => ticket, "hresult" => "0x80040408", "message" => "Could not start QuickBooks." })
    end

    assert_equal 1, @item.logs.where(event: "sync_failed").count
    assert_equal 1, DebugLogEntry.where(provider_key: "quickbooks", family: @item.family).count
  end

  private
    # Answers until the run is over, or for ten requests.
    def finish_session(ticket, request)
      10.times do
        progress = answer(ticket, @quickbooks.process(request))
        return progress unless progress.between?(0, 99)

        request = next_request(ticket)
      end
      flunk "The run does not end"
    end

    def assert_held_back(problem)
      assert_match problem, @item.mappings.where.not(problem: nil).sole.problem
      assert_empty @item.postings.rejected
      assert_equal 1, @item.reload.planner.waiting[:account_problem]
    end
end
