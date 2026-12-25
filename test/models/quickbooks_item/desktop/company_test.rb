require "test_helper"

class QuickbooksItem::Desktop::CompanyTest < ActiveSupport::TestCase
  include QuickbooksDesktopTestHelper

  NAME = "Rock Castle Construction".freeze
  ELSEWHERE = 'D:\\Copies\\rock castle.qbw'.freeze

  setup do
    @quickbooks = FakeQuickbooks.new
    @item = create_desktop_item
  end

  test "a file in another place gets nothing, whatever its name and stamp say" do
    bind
    ticket, request = reach_posting(@quickbooks, host_answer: company_answer(stamp: @item.web_connector_file_id))
    @quickbooks.process(request)
    close(ticket)

    travel 1.hour do
      ticket = sign_in_web_connector
      stopped = next_request(ticket, host_answer: company_answer(stamp: @item.web_connector_file_id), company_file: ELSEWHERE)
      answer(ticket, company_answer(stamp: @item.web_connector_file_id)) if stopped.present?

      assert_includes last_error(ticket), ELSEWHERE
      assert_equal "", next_request(ticket, company_file: ELSEWHERE)
    end
    assert @item.postings.sole.sending?
    assert_equal [ NAME, ELSEWHERE, COMPANY_FILE ], @item.reload.then { |item| [ item.pending_company_name, item.pending_company_file, item.company_file ] }
  end

  test "a person settles that the file was moved" do
    bind
    @item.meet_company(name: "New Name", path: ELSEWHERE, stamps: [])

    assert_not @item.confirm_company_moved!('E:\\something else.qbw')
    assert @item.confirm_company_moved!(ELSEWHERE)

    assert_equal [ "New Name", ELSEWHERE, nil ], @item.reload.then { |item| [ item.name, item.company_file, item.pending_company_file ] }
    assert_equal @item, @item.meet_company(name: "New Name", path: ELSEWHERE, stamps: [])
    assert_not @item.confirm_company_moved!(nil)
  end

  test "a file that another connection knows can't be confirmed" do
    bind
    create_quickbooks_item(edition: "desktop", company_key: "other", company_file: ELSEWHERE, accounts: [])
    @item.meet_company(name: NAME, path: ELSEWHERE, stamps: [])

    assert_not @item.confirm_company_moved!(ELSEWHERE)
    assert_equal COMPANY_FILE, @item.reload.company_file
  end

  test "a renamed company is known by its place and stamp" do
    bind

    assert_equal @item, @item.meet_company(name: "New Name", path: COMPANY_FILE.upcase, stamps: [ @item.web_connector_file_id ])
    assert_equal [ "New Name", "new name" ], [ @item.name, @item.company_key ]
  end

  test "another company in the same place gets nothing" do
    bind

    assert_nil @item.meet_company(name: "Other Company", path: COMPANY_FILE, stamps: [ "{SOMEONE-ELSE}" ])
    assert_nil @item.meet_company(name: NAME, path: "", stamps: [ @item.web_connector_file_id ])
    assert_equal NAME, @item.name
  end

  test "finding the company again forgets the other file" do
    bind
    @item.meet_company(name: NAME, path: ELSEWHERE, stamps: [])
    @item.meet_company(name: NAME, path: COMPANY_FILE, stamps: [])

    assert_nil @item.reload.pending_company_file
  end

  test "a new connection refuses a company that anything ties to another one" do
    earlier = create_quickbooks_item(edition: "desktop", company_key: NAME.downcase, company_file: COMPANY_FILE, accounts: [],
                                     web_connector_file_id: "{EARLIER}", connected_at: nil, sending_enabled: false)
    new_file = { name: "New Company", path: 'C:\\new.qbw', stamps: [ "{UNKNOWN}" ] }

    { name: NAME, path: COMPANY_FILE, stamps: [ "{EARLIER}" ] }.each do |field, value|
      assert_nil @item.meet_company(**new_file, field => value), "#{field} alone"
    end
    assert_nil @item.meet_company(**new_file, name: NAME, stamps: [ "{EARLIER}" ]), "a moved file, or a copy"
    assert_equal 2, QuickbooksItem.desktop.count
    assert_nil @item.reload.company_key

    assert_equal earlier, @item.meet_company(name: NAME, path: COMPANY_FILE, stamps: [])
  end

  test "a new connection takes any other company" do
    create_quickbooks_item(edition: "desktop", company_key: "other", company_file: ELSEWHERE, web_connector_file_id: "{OTHER}", accounts: [])

    assert_equal @item, @item.meet_company(name: NAME, path: COMPANY_FILE, stamps: [ "{UNKNOWN}" ])
  end

  test "asks QuickBooks for the stamp before tying a new connection" do
    ticket = sign_in_web_connector

    assert_match "CompanyQueryRq", next_request(ticket, host_answer: company_answer.gsub(%r{<DataExtRet>.*</DataExtRet>}m, ""))
    assert_nil @item.reload.company_key
  end

  test "a family with a company of the same name changes nothing for another" do
    other_family = families(:empty)
    account = other_family.accounts.create!(name: "Checking", balance: 0, currency: "USD", accountable: Depository.new)
    theirs = QuickbooksItem.create!(family: other_family, edition: "desktop", name: NAME, company_key: NAME.downcase, company_file: COMPANY_FILE)
    bind
    ours = create_settled_transaction(name: "Same", amount: 42)
    twin = create_settled_transaction(account: account, name: "Same", amount: 42, category: nil)
    posting = theirs.postings.create!(kind: "expense", status: "sent", date: twin.date, amount: 42, currency: "USD", request_id: "theirs")
    claim = posting.posting_entries.create!(quickbooks_item: theirs, entry_id: twin.id, root_entry_id: twin.id, account_id: account.id,
                                            date: twin.date, amount: 42, root_amount: 42)
    # Gone from Sure, which is when a look-alike could take over a claim.
    twin.destroy!

    assert_equal @item, @item.meet_company(name: NAME, path: COMPANY_FILE, stamps: [])
    run_session(@quickbooks)

    assert @item.posting_entries.exists?(entry_id: ours.id)
    assert_equal 2, @quickbooks.transactions.size
    assert_nil claim.reload.relinked_at
    assert_nil theirs.reload.pending_company_file
  end

  test "stops when another company is opened during the run" do
    create_settled_transaction
    ticket = sign_in_web_connector
    next_request(ticket, host_answer: company_answer)
    answer(ticket, @quickbooks.process(QuickbooksItem::Desktop::Qbxml.account_query([ "Checking Account" ])))

    assert_equal "", next_request(ticket, company_file: ELSEWHERE)
    assert_match "during the run", last_error(ticket)
  end

  private
    # Ties the connection to the company, with a transaction ready to go.
    def bind
      @item.meet_company(name: NAME, path: COMPANY_FILE, stamps: [ "{UNKNOWN}" ])
      create_settled_transaction
    end
end
