require "test_helper"

class Quickbooks::ChartTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  setup do
    @family = families(:dylan_family)
    @checking = accounts(:depository)
    @checking.update!(name: "Checking")
    @parent = @family.categories.create!(name: "Home", color: "#000000")
    @child = @family.categories.create!(name: "Repairs", color: "#000000", parent: @parent)
  end

  test "uses an account of the same name and kind, whatever its case" do
    company = quickbooks_company(accounts: [ [ "CHECKING", "Bank" ], [ "Home", "Cost of Goods Sold" ] ])

    assert_equal "1", reference("account:#{@checking.id}")
    assert_equal "2", reference("category:#{@parent.id}")
    assert_empty company.requests
  end

  test "makes its own when the name belongs to another kind of account" do
    company = quickbooks_company(accounts: [ [ "Checking", "Expense" ] ])

    made = reference("account:#{@checking.id}")

    assert_equal company.account_id("Checking (Sure)"), made
  end

  test "a subcategory goes under its parent and takes its type" do
    company = quickbooks_company(accounts: [ [ "Home", "Other Expense" ] ])

    made = reference("category:#{@child.id}")

    assert_equal company.account_id("Home:Repairs"), made
    assert_equal "Other Expense", company.chart.last["AccountType"]
    assert_equal({ "value" => "1" }, company.requests.last.last["ParentRef"])
  end

  test "keeps its choice when either side is renamed" do
    company = quickbooks_company(accounts: [ [ "Checking", "Bank" ] ])
    reference("account:#{@checking.id}")

    @checking.update!(name: "Everyday")
    company.chart.first.merge!("Name" => "Old bank", "FullyQualifiedName" => "Old bank")

    assert_equal "1", reference("account:#{@checking.id}")
    assert_empty company.requests
  end

  test "two Sure accounts of one name get an account each" do
    other = @family.accounts.create!(name: "Checking", balance: 0, currency: "USD", accountable: Depository.new, owner: users(:family_admin))
    quickbooks_company(accounts: [ [ "Checking", "Bank" ] ])

    assert_not_equal reference("account:#{@checking.id}"), reference("account:#{other.id}")
  end

  test "names lose what QuickBooks refuses and stay within its limit" do
    company = quickbooks_company
    @checking.update!(name: %(Joint: "ours" #{"x" * 200}))

    reference("account:#{@checking.id}")

    name = company.chart.sole["Name"]
    assert_equal 100, name.length
    assert_match(/\AJoint- 'ours' x+\z/, name)
  end

  private
    def reference(source_key)
      @connection ||= quickbooks_connection(accounts: [ @checking ]).tap(&:refresh_company!)
      Quickbooks::Chart.new(@connection.reload).reference(source_key)[:value]
    end
end
