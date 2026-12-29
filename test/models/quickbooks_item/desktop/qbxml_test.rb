require "test_helper"

class QuickbooksItem::Desktop::QbxmlTest < ActiveSupport::TestCase
  include QuickbooksDesktopTestHelper

  TAG = "[Sure 0123456789abcdef0123]".freeze

  # The order of Intuit's qbXML reference, for the elements Sure uses.
  ORDER = {
    "CheckAdd" => %w[AccountRef RefNumber TxnDate Memo ExpenseLineAdd],
    "CreditCardChargeAdd" => %w[AccountRef TxnDate Memo ExpenseLineAdd],
    "CreditCardCreditAdd" => %w[AccountRef TxnDate Memo ExpenseLineAdd],
    "DepositAdd" => %w[TxnDate DepositToAccountRef Memo DepositLineAdd],
    "TransferAdd" => %w[TxnDate TransferFromAccountRef TransferToAccountRef Amount Memo],
    "JournalEntryAdd" => %w[TxnDate JournalDebitLine JournalCreditLine]
  }.freeze
  LINE_ORDER = {
    "ExpenseLineAdd" => %w[AccountRef Amount Memo], "DepositLineAdd" => %w[AccountRef Memo Amount],
    "JournalDebitLine" => %w[AccountRef Amount Memo], "JournalCreditLine" => %w[AccountRef Amount Memo]
  }.freeze

  setup do
    @item = create_desktop_item
  end

  test "writes each kind in QuickBooks' order" do
    { "expense" => "CheckAdd", "deposit" => "DepositAdd", "charge" => "CreditCardChargeAdd",
      "card_credit" => "CreditCardCreditAdd", "transfer" => "TransferAdd" }.each do |kind, element|
      assert_in_order element, request_for(kind)
    end
    assert_in_order "JournalEntryAdd", request_for("transfer", counter: "credit_card")
  end

  test "names the message set and keeps to the header QuickBooks expects" do
    request = request_for("expense", answered_request_id: "aaaaaaaaaaaaaaaaaaaa")

    assert request.start_with?('<?xml version="1.0" encoding="utf-8"?><?qbxml version="13.0"?><QBXML>')
    assert_includes request, '<QBXMLMsgsRq onError="stopOnError" newMessageSetID="0123456789abcdef0123" oldMessageSetID="aaaaaaaaaaaaaaaaaaaa">'
  end

  test "leaves the check number blank" do
    assert_includes request_for("expense"), "<RefNumber></RefNumber>"
  end

  test "writes amounts with two decimals and moves a transfer the right way" do
    transfer = parse(request_for("transfer", amount: 1200))
    assert_equal [ "1200.00", "FROM", "TO" ], [ "Amount", "TransferFromAccountRef/ListID", "TransferToAccountRef/ListID" ].map { |path| transfer.at_xpath("//TransferAdd/#{path}").text }

    journal = parse(request_for("transfer", counter: "credit_card"))
    assert_equal [ "TO", "FROM" ], [ "Debit", "Credit" ].map { |side| journal.at_xpath("//Journal#{side}Line/AccountRef/ListID").text }
  end

  test "puts the payee in the memo, once" do
    assert_equal "Corner Shop - Milk #{TAG}", memo(payee: "Corner Shop", memo: "Milk")
    assert_equal "Corner Shop #{TAG}", memo(payee: "Corner Shop", memo: "CORNER SHOP")
    assert_equal "Milk #{TAG}", memo(payee: nil, memo: "Milk")
  end

  test "escapes text and drops what QuickBooks can't store" do
    request = request_for("expense", memo: "Café <A&B>\u0001 \u{1F354} 日本")

    assert request.ascii_only?
    assert_includes request, "Caf&#233; &lt;A&amp;B&gt; &#26085;&#26412;"
    assert_equal "Café <A&B> 日本 #{TAG}", parse(request).at_xpath("//CheckAdd/Memo").text
  end

  test "cuts a long memo, never the tag that finds the posting again" do
    long = memo(payee: nil, memo: "x" * 5000)

    assert_equal 4095, long.length
    assert long.end_with?("x #{TAG}")
    assert_equal TAG, memo(payee: nil, memo: nil)
  end

  test "names the posting on the request and on every line" do
    { "deposit" => "DepositAdd", "transfer" => "JournalEntryAdd" }.each do |kind, element|
      request = parse(request_for(kind, counter: "credit_card"))
      assert_equal "0123456789abcdef0123", request.at_xpath("//#{element}Rq/@requestID").value
      assert request.xpath("//Memo").all? { |memo| memo.text.end_with?(TAG) }
    end
  end

  # As in Intuit's reference: the date filter, then IncludeLineItems, which only a
  # journal entry needs because its memos are on the lines.
  test "looks for a posting of each type a month around its day" do
    { "expense" => "Check", "deposit" => "Deposit", "charge" => "CreditCardCharge", "card_credit" => "CreditCardCredit",
      "transfer" => "Transfer" }.each do |kind, type|
      query = query_for(type, request_for(kind))
      assert_equal %w[MaxReturned TxnDateRangeFilter], query.elements.map(&:name)
      assert_equal "Start", query["iterator"]
    end

    query = query_for("JournalEntry", request_for("transfer", counter: "credit_card"))
    assert_equal %w[MaxReturned TxnDateRangeFilter IncludeLineItems], query.elements.map(&:name)
    assert_equal %w[2026-10-31 2027-01-01], query.xpath("./TxnDateRangeFilter/*").map(&:text)
  end

  test "asks for fewer journal entries at a time, which carry their lines" do
    assert_equal "500", query_for("Check", request_for("expense")).at_xpath("./MaxReturned").text
    assert_equal "100", query_for("JournalEntry", request_for("transfer", counter: "credit_card")).at_xpath("./MaxReturned").text
  end

  test "adds an account under its parent" do
    request = QuickbooksItem::Desktop::Qbxml.account_add(name: "Hotels", type: "Expense", parent_id: "80000001-1")

    assert_equal %w[Name ParentRef AccountType], parse(request).at_xpath("//AccountAdd").elements.map(&:name)
  end

  private
    def request_for(kind, counter: "bank", amount: 12.3, payee: nil, memo: "Milk", answered_request_id: nil)
      posting = @item.postings.new(kind: kind, date: Date.new(2026, 12, 1), amount: amount, currency: "USD",
                                   request_id: "0123456789abcdef0123", document: { payee: payee, memo: memo })
      QuickbooksItem::Desktop::Qbxml.posting(posting, account: QuickbooksMapping.new(kind: "bank", remote_id: "FROM"),
        counter: QuickbooksMapping.new(kind: counter, remote_id: "TO"), answered_request_id: answered_request_id)
    end

    def query_for(type, request)
      posting = QuickbooksPosting.new(request_body: request, request_id: "0123456789abcdef0123", date: Date.new(2026, 12, 1))
      parse(QuickbooksItem::Desktop::Qbxml.posting_query(posting)).at_xpath("//#{type}QueryRq[@requestID]")
    end

    def memo(**attributes)
      parse(request_for("expense", **attributes)).at_xpath("//CheckAdd/Memo").text
    end

    def parse(request)
      Nokogiri::XML(request) { |config| config.strict }
    end

    def assert_in_order(element, request)
      transaction = parse(request).at_xpath("/QBXML/QBXMLMsgsRq/#{element}Rq/#{element}")
      assert transaction, "expected a #{element}"
      assert_equal ORDER.fetch(element), transaction.elements.map(&:name)
      transaction.elements.each { |line| assert_equal LINE_ORDER[line.name], line.elements.map(&:name) if LINE_ORDER.key?(line.name) }
    end
end
