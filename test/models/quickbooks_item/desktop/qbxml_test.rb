require "test_helper"

class QuickbooksItem::Desktop::QbxmlTest < ActiveSupport::TestCase
  include QuickbooksDesktopTestHelper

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
    assert_equal "Corner Shop - Milk", memo(payee: "Corner Shop", memo: "Milk")
    assert_equal "Corner Shop", memo(payee: "Corner Shop", memo: "CORNER SHOP")
    assert_equal "Milk", memo(payee: nil, memo: "Milk")
  end

  test "escapes text and drops what QuickBooks can't store" do
    request = request_for("expense", memo: "Café <A&B>\u0001 \u{1F354} 日本")

    assert request.ascii_only?
    assert_includes request, "Caf&#233; &lt;A&amp;B&gt; &#26085;&#26412;"
    assert_equal "Café <A&B> 日本", parse(request).at_xpath("//CheckAdd/Memo").text
  end

  test "limits the memo" do
    assert_equal 4095, memo(payee: nil, memo: "x" * 5000).length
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
