require "test_helper"

class Contribution::TrackerTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @user = users(:family_admin)
    @ira = investment("ira")
  end

  test "counts labeled contributions and transfers from ordinary accounts" do
    contribute(@ira, 1000)
    transfer(from: accounts(:depository), to: @ira, amount: 500)
    contribute(@ira, 40, label: "Dividend")
    create_transaction(account: @ira, amount: -25, date: Date.new(2026, 3, 1), name: "Unlabeled deposit")

    summary = summary_for("ira")

    assert_equal 1500, summary.employee
    assert_equal 7500 - 1500, summary.remaining
    assert_equal [ false ], summary.rows.reject(&:counted).map(&:counted)
  end

  test "a rollover between retirement accounts is not a contribution" do
    transfer(from: investment("401k"), to: @ira, amount: 9000)

    assert_equal 0, summary_for("ira").employee
  end

  test "an IRA deposit made by April 15 can count for the year before" do
    travel_to Date.new(2027, 4, 20) do
      entry = contribute(@ira, 700, date: Date.new(2027, 4, 15))

      assert_equal 0, summary_for("ira").employee

      entry.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employee")

      assert_equal 700, summary_for("ira").employee
      assert_equal 0, summary_for("ira", year: 2027).employee
      assert_equal [ 2027 ], Contribution::Tracker.tax_years_for(contribute(@ira, 1, date: Date.new(2027, 4, 16)))
    end
  end

  test "employer money uses the HSA and 457(b) limits but not the 401(k) deferral limit" do
    plan = investment("401k")
    hsa = investment("hsa")
    deferred_comp = investment("457b")
    [ plan, hsa, deferred_comp ].each do |account|
      contribute(account, 1000)
      contribute(account, 300).entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employer")
    end

    assert_equal 24_500 - 1000, summary_for("workplace").remaining
    assert_equal 1300, summary_for("workplace").combined
    assert_equal 4400 - 1300, summary_for("hsa").remaining
    assert_equal 24_500 - 1300, summary_for("457b").remaining
  end

  test "catch-up follows the age reached in the year and HSA coverage" do
    contribute(@ira, 1)
    contribute(investment("401k"), 1)
    contribute(investment("hsa"), 1)

    assert @user.update_contribution_profile(birth_year: "1965", hsa_coverage: "family", tax_year: 2026)

    assert_equal 24_500 + 11_250, summary_for("workplace").limit
    assert_equal 7500 + 1100, summary_for("ira").limit
    assert_equal 8750 + 1000, summary_for("hsa").limit
    assert_not @user.update_contribution_profile(birth_year: "65", hsa_coverage: "family", tax_year: 2026)
  end

  test "a rollover from a plan with no tracked limit is not a contribution" do
    transfer(from: investment("sep_ira"), to: @ira, amount: 50_000)

    assert_equal 0, summary_for("ira").employee
  end

  test "employer money uses neither the IRA limit nor the SIMPLE deferral limit" do
    [ @ira, investment("simple_ira") ].each do |account|
      contribute(account, 300).entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employer")
    end

    assert_equal 7500, summary_for("ira").remaining
    assert_equal 17_000, summary_for("simple").remaining
  end

  test "a rollover from a tax-advantaged crypto account is not a contribution" do
    wallet = @family.accounts.create!(name: "Crypto IRA", balance: 0, currency: "USD", owner: @user,
                                      accountable: Crypto.new(tax_treatment: "tax_deferred"))
    transfer(from: wallet, to: @ira, amount: 9000)

    assert_equal 0, summary_for("ira").employee
  end

  test "a closed account still uses up the year's limit" do
    plan = investment("401k")
    contribute(plan, 1000)
    contribute(investment("401k"), 500)
    plan.update!(status: "disabled")

    assert_equal 1500, summary_for("workplace").employee
  end

  test "401(k) and SIMPLE deferrals share one limit" do
    contribute(investment("401k"), 20_000)
    contribute(investment("simple_ira"), 10_000)

    assert_equal 24_500 - 30_000, summary_for("workplace").remaining
    assert_equal 24_500 - 30_000, summary_for("simple").remaining
  end

  test "catch-up raises the combined ceiling too" do
    contribute(investment("401k"), 1)
    @user.update_contribution_profile(birth_year: "1970", hsa_coverage: "self_only", tax_year: 2026)

    assert_equal 72_000 + 8_000, summary_for("workplace").total_limit
  end

  test "ignores entries that are not in US dollars" do
    contribute(@ira, 1000).update!(currency: "JPY")
    contribute(@ira, 1)

    assert_equal 1, summary_for("ira").employee
  end

  test "leaves out accounts the user cannot see" do
    contribute(@ira, 1000)

    summaries = Contribution::Tracker.new(user: users(:family_member), year: 2026).summaries

    assert_not_includes summaries.flat_map(&:rows).map { _1.entry.account }, @ira
  end

  test "HSA coverage is kept per tax year" do
    contribute(investment("hsa"), 1, date: Date.new(2025, 6, 1))
    contribute(investment("hsa"), 1)
    @user.update_contribution_profile(birth_year: "", hsa_coverage: "self_only", tax_year: 2025)
    @user.update_contribution_profile(birth_year: "", hsa_coverage: "family", tax_year: 2026)

    assert_equal 4300, summary_for("hsa", year: 2025).limit
    assert_equal 8750, summary_for("hsa").limit
    assert_equal "family", @user.contribution_profile(2027)[:hsa_coverage]
  end

  test "every year has a limit for every group and coverage" do
    Contribution::Limits.years.each do |year|
      assert Contribution::Limits.sources(year).any?
      Contribution::Limits.groups.each do |group|
        Contribution::Limits::HSA_COVERAGES.each do |coverage|
          assert_operator Contribution::Limits.limit(year:, group:, hsa_coverage: coverage, birth_year: 1960), :>, 0
        end
      end
    end
  end

  private
    def investment(subtype)
      @family.accounts.create!(name: "My #{subtype}", balance: 0, currency: "USD", owner: @user, accountable: Investment.new(subtype: subtype))
    end

    def contribute(account, amount, date: Date.new(2026, 3, 1), label: "Contribution")
      entry = create_transaction(account: account, amount: -amount, date: date)
      entry.entryable.update!(investment_activity_label: label)
      entry
    end

    def transfer(from:, to:, amount:)
      outflow = create_transaction(account: from, amount: amount, date: Date.new(2026, 3, 2), kind: "investment_contribution")
      inflow = create_transaction(account: to, amount: -amount, date: Date.new(2026, 3, 2), kind: "funds_movement")
      Transfer.create!(inflow_transaction: inflow.entryable, outflow_transaction: outflow.entryable)
    end

    def summary_for(group, year: 2026)
      Contribution::Tracker.new(user: @user, year: year).summaries.find { _1.owner == @user && _1.group == group }
    end
end
