require "test_helper"

class Contribution::CountingRulesTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @account = @user.family.accounts.create!(name: "My IRA", balance: 0, currency: "USD", owner: @user, accountable: Investment.new(subtype: "ira"))
  end

  test "the deadline moves past a weekend and Emancipation Day" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2028, 4, 18))

    assert_equal [ 2027, 2028 ], Contribution::Tracker.tax_years_for(entry)
  end

  test "no year without listed limits is offered" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2025, 2, 1))

    assert_equal [ 2025 ], Contribution::Tracker.tax_years_for(entry)
  end

  test "an employer match is not counted as the person's own money" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "Employer Match")
    entry.entryable.update!(investment_activity_label: "Contribution")

    row = Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows.first

    assert_equal "employer", row.source
  end

  test "splitting a deposit keeps how it was designated" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1))
    entry.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employer")

    children = entry.split!([ { name: "A", amount: -60 }, { name: "B", amount: -40 } ])

    assert_equal [ "employer", "employer" ], children.map { _1.entryable.contribution["source"] }
  end

  test "a decision picked along with the first maturity date is kept" do
    depository = Depository.create!(subtype: "cd", maturity_decision: "withdraw")
    depository.update!(maturity_date: Date.new(2027, 1, 1))

    assert_equal "withdraw", depository.maturity_decision
  end
end
