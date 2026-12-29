require "test_helper"

class QuickbooksItem::ChartOfAccountsTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  setup do
    @item = create_quickbooks_item(accounts: [])
    @family = @item.family
  end

  test "prepares accounts switched off, so nothing is sent before it is chosen" do
    @item.chart.prepare!

    mapping = @item.mappings.find_by!(key: QuickbooksMapping.key_for(accounts(:depository)))
    assert_equal [ "bank", "Checking Account", false ], [ mapping.kind, mapping.remote_name, mapping.enabled ]
    assert_empty @item.enabled_account_ids
  end

  test "does not name accounts the sender cannot open" do
    accounts(:depository).update!(owner: users(:family_member))

    @item.chart.prepare!

    assert_not @item.mappings.exists?(key: QuickbooksMapping.key_for(accounts(:depository)))
  end

  test "keeps the name it first gave after a rename in Sure" do
    category = create_category("Fuel")
    first = @item.chart.for_category(category)
    category.update!(name: "Petrol")

    assert_equal first, @item.chart.for_category(category)
    assert_equal "Fuel", @item.chart.for_category(category).remote_name
  end

  test "gives clashing names a suffix, ignoring case" do
    accounts(:depository).update!(name: "Travel")
    @item.chart.for_account(accounts(:depository))

    assert_equal "travel (Category)", @item.chart.for_category(create_category("travel")).remote_name
    accounts(:credit_card).update!(name: "TRAVEL")
    assert_match(/\ATRAVEL \(\h{6}\)\z/, @item.chart.for_account(accounts(:credit_card)).remote_name)
  end

  test "nests a subcategory under its parent with the parent's kind" do
    parent = create_category("Auto")
    child = create_category("Fuel: diesel", parent: parent)
    create_settled_transaction(category: child, amount: 20)

    mapping = @item.chart.for_category(child)

    assert_equal "Auto:Fuel- diesel", mapping.remote_name
    assert_equal %w[expense expense], [ mapping.kind, @item.chart.for_category(parent).kind ]
  end

  test "a category that was never spent from is income" do
    category = create_category("Salary")
    create_settled_transaction(category: category, amount: -500)

    assert @item.chart.for_category(category).income?
  end

  test "shortens names to what the edition accepts and keeps them distinct" do
    @item.update!(edition: "desktop")
    long = "A category name far longer than Desktop allows"

    first = @item.chart.for_category(create_category("#{long} one")).remote_name
    second = @item.chart.for_category(create_category("#{long} two")).remote_name

    assert_operator [ first.length, second.length ].max, :<=, 31
    assert_not_equal first, second
  end

  test "pointing a mapping elsewhere forgets the old QuickBooks id" do
    mapping = @item.chart.for_category(create_category("Fuel"))
    mapping.update!(remote_id: "42")

    mapping.update!(remote_name: ' Vehicle : "Fuel" ')

    assert_equal "Vehicle:'Fuel'", mapping.remote_name
    assert_nil mapping.reload.remote_id
  end

  test "names for Desktop are told apart by what QuickBooks Desktop will hold" do
    item = create_quickbooks_item(edition: "desktop", company_key: "desktop-1")
    plain = item.chart.for_category(item.family.categories.create!(name: "Snacks", color: "#000000"))
    emoji = item.chart.for_category(item.family.categories.create!(name: "\u{1F354} Snacks", color: "#000000"))

    assert_equal "Snacks", plain.remote_name
    assert_equal "Snacks (Category)", emoji.remote_name

    emoji.update!(remote_name: "Fast \u{1F354} food:\u{1F35F} Fries")
    assert_equal "Fast food:Fries", emoji.remote_name
    assert_not emoji.update(remote_name: "\u{1F354}")
  end

  private
    def create_category(name, parent: nil)
      @family.categories.create!(name: name, color: "#12B76A", lucide_icon: "tag", parent: parent)
    end
end
