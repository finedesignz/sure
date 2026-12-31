require "test_helper"

class Contribution::CountingRulesTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @account = @user.family.accounts.create!(name: "My IRA", balance: 0, currency: "USD", owner: @user, accountable: Investment.new(subtype: "ira"))
  end

  test "unmatched rollover names do not count unless explicitly designated" do
    [ "Rollover from ACME 401k", "Roll-over from IRA", "Rollovers from Fidelity", "Rolled over from 401k", "ROLLOVERCONTRIB",
      "Roth conversion", "ROTH CONV", "Roth IRA conversion", "Backdoor Roth IRA Conversion", "Roth 401k conversion", "Roth 401(k) conversion",
      "In-plan Roth conversion", "Conversion (incoming)", "IRA Conversion", "Traditional IRA conversion", "Conversion to a Roth IRA",
      "Conversion contribution", "Conversion from traditional IRA", "IRA recharacterization", "Recharacterized contribution",
      "Trustee transfer", "Trustee-to-trustee" ].each do |name|
      entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: name)
      entry.entryable.update!(investment_activity_label: "Contribution")

      tracker = Contribution::Tracker.new(user: @user, year: 2026)
      row = tracker.summaries.first.rows.find { _1.entry.id == entry.id }
      assert_not row.counted, name
      assert_equal entry, tracker.candidate(entry.id)

      entry.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employee")
      assert Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows.find { _1.entry.id == entry.id }.counted
    end
  end

  test "splitting a rollover does not turn it into contributions" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "Rollover from ACME 401k")
    entry.entryable.update!(investment_activity_label: "Contribution")

    children = entry.split!([ { name: "A", amount: -60 }, { name: "B", amount: -40 } ])

    assert_equal 0, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used

    children.first.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employee")

    assert_equal 60, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
  end

  test "a rollover that passed through checking does not count" do
    savings = @user.family.accounts.create!(name: "Savings", balance: 500, currency: "USD", owner: @user, accountable: Depository.new(subtype: "savings"))
    transfer = create_transfer(from_account: savings, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))
    transfer.inflow_transaction.entry.update!(name: "Rollover from ACME 401k")

    assert_equal 0, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
  end

  test "an employer match for an employee is employer money" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "Employer match for employee")
    entry.entryable.update!(investment_activity_label: "Contribution")

    assert_equal "employer", Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows.first.source
  end

  test "a suggested transfer match does not decide whose money it is" do
    savings = @user.family.accounts.create!(name: "Savings", balance: 500, currency: "USD", owner: @user, accountable: Depository.new(subtype: "savings"))
    transfer = create_transfer(from_account: savings, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))
    transfer.update!(status: "pending")
    transfer.inflow_transaction.entry.update!(name: "Employer match for employee")

    assert_equal "employer", Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows.first.source
  end

  test "a suggested match with a retirement account does not hide a contribution" do
    plan = @user.family.accounts.create!(name: "My 401k", balance: 500, currency: "USD", owner: @user, accountable: Investment.new(subtype: "401k"))
    transfer = create_transfer(from_account: plan, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))
    transfer.update!(status: "pending")
    entry = transfer.inflow_transaction.entry
    entry.update!(name: "Payroll contribution")
    entry.entryable.update!(investment_activity_label: "Contribution")

    ira = Contribution::Tracker.new(user: @user, year: 2026).summaries.find { _1.group == "ira" }

    assert_equal 100, ira.used
  end

  test "a source account's name does not make a transfer a rollover" do
    savings = @user.family.accounts.create!(name: "Roth Conversion Savings", balance: 500, currency: "USD", owner: @user, accountable: Depository.new(subtype: "savings"))
    create_transfer(from_account: savings, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))

    assert_equal 100, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
  end

  test "a source account's name is ignored however the bank capitalizes it" do
    savings = @user.family.accounts.create!(name: "Roth Conversion Savings (1)", balance: 500, currency: "USD", owner: @user, accountable: Depository.new(subtype: "savings"))
    transfer = create_transfer(from_account: savings, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))
    transfer.inflow_transaction.entry.update!(name: "TRANSFER FROM ROTH CONVERSION SAVINGS (1)")

    assert_equal 100, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
  end

  test "a memo cut short from the source account's name is not a rollover" do
    savings = @user.family.accounts.create!(name: "Roth Conversion Savings (1)", balance: 500, currency: "USD", owner: @user, accountable: Depository.new(subtype: "savings"))
    transfer = create_transfer(from_account: savings, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))
    transfer.inflow_transaction.entry.update!(name: "Roth Conversion Savings")

    assert_equal 100, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
  end

  test "rollover wording longer than the source account's name still counts as a rollover" do
    source = @user.family.accounts.create!(name: "IRA", balance: 500, currency: "USD", owner: @user, accountable: Investment.new(subtype: "ira"))
    transfer = create_transfer(from_account: source, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))
    transfer.update!(status: "pending")
    entry = transfer.inflow_transaction.entry
    entry.update!(name: "IRA conversion")
    entry.entryable.update!(investment_activity_label: "Contribution")

    ira = Contribution::Tracker.new(user: @user, year: 2026).summaries.find { _1.group == "ira" }

    assert_equal 0, ira.used
  end

  test "a split line that keeps the deposit's name does not speak for the other lines" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "Employer Match")

    entry.split!([ { name: "Employer Match", amount: -70 }, { name: "Prior year part", amount: -30 } ])
    rows = Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows

    assert_equal [ "employer", "employer" ], rows.map(&:source)
  end

  test "splitting a combined deposit leaves the person's own lines theirs" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "401k contribution and employer match")

    entry.split!([ { name: "401k contribution", amount: -70 }, { name: "Match", amount: -30 } ])
    rows = Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows

    assert_equal({ "401k contribution" => "employee", "Match" => "employer" }, rows.to_h { [ _1.entry.name, _1.source ] })
  end

  test "splitting an employer match keeps it employer money" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "Employer Match")
    entry.entryable.update!(investment_activity_label: "Contribution")

    entry.split!([ { name: "A", amount: -70 }, { name: "My deferral", amount: -30 } ])
    rows = Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows

    assert_equal({ "A" => "employer", "My deferral" => "employee" }, rows.to_h { [ _1.entry.name, _1.source ] })
  end

  test "a contribution whose name only mentions such words still counts" do
    names = [ "Contribution to Rollover IRA", "Payroll contribution - Power Conversion Inc", "401k contribution Trustee: Fidelity",
              "Employer matching contribution via trustee", "Payroll overtime deferral" ]
    names.each do |name|
      entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: name)
      entry.entryable.update!(investment_activity_label: "Contribution")
    end

    rows = Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows

    assert_equal names.sort, rows.select(&:counted).map { _1.entry.name }.sort
  end

  test "a pending inflow is neither counted nor available to designate until posted" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1))
    entry.entryable.update!(investment_activity_label: "Contribution", extra: { "plaid" => { "pending" => true } })
    entry.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employee")

    travel_to Date.new(2026, 6, 1) do
      tracker = Contribution::Tracker.new(user: @user, year: 2026)
      assert_equal 0, tracker.summaries.first.used
      assert_empty tracker.summaries.first.rows
      assert_raises(ActiveRecord::RecordNotFound) { tracker.candidate(entry.id) }

      entry.entryable.update!(extra: entry.entryable.extra.merge("plaid" => { "pending" => false }))
      assert_equal 100, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
    end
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

  test "a matching contribution is employer money" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1), name: "Matching contribution")
    entry.entryable.update!(investment_activity_label: "Contribution")

    assert_equal "employer", Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows.first.source
  end

  test "a transfer from the person's own account is their money whatever it is called" do
    savings = @user.family.accounts.create!(name: "Match Day Savings", balance: 500, currency: "USD", owner: @user, accountable: Depository.new(subtype: "savings"))
    create_transfer(from_account: savings, to_account: @account, amount: 100, date: Date.new(2026, 5, 1))

    row = Contribution::Tracker.new(user: @user, year: 2026).summaries.first.rows.first

    assert_equal "employee", row.source
  end

  test "splitting a deposit keeps how it was designated" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1))
    entry.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employer")

    children = entry.split!([ { name: "A", amount: -60 }, { name: "B", amount: -40 } ])

    assert_equal [ "employer", "employer" ], children.map { _1.entryable.contribution["source"] }
  end

  test "a scheduled deposit counts once its date arrives" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2026, 6, 2))
    entry.entryable.update!(investment_activity_label: "Contribution")

    travel_to Date.new(2026, 6, 1) do
      tracker = Contribution::Tracker.new(user: @user, year: 2026)

      assert_equal 0, tracker.summaries.first.used
      assert_raises(ActiveRecord::RecordNotFound) { tracker.candidate(entry.id) }
    end

    travel_to Date.new(2026, 6, 2) do
      assert_equal 100, Contribution::Tracker.new(user: @user, year: 2026).summaries.first.used
    end
  end

  test "only entries the page lists can be designated" do
    excluded = create_transaction(account: @account, amount: -100, date: Date.new(2026, 5, 1))
    excluded.update!(excluded: true)
    dividend = create_transaction(account: @account, amount: -5, date: Date.new(2026, 5, 1))
    dividend.entryable.update!(investment_activity_label: "Dividend")

    tracker = Contribution::Tracker.new(user: @user, year: 2026)

    assert_raises(ActiveRecord::RecordNotFound) { tracker.candidate(excluded.id) }
    assert_raises(ActiveRecord::RecordNotFound) { tracker.candidate(dividend.id) }
  end

  test "an entry can be designated only from a year's page that lists it" do
    entry = create_transaction(account: @account, amount: -100, date: Date.new(2025, 12, 31))

    assert_raises(ActiveRecord::RecordNotFound) { Contribution::Tracker.new(user: @user, year: 2026).candidate(entry.id) }
    assert_equal entry, Contribution::Tracker.new(user: @user, year: 2025).candidate(entry.id)
  end

  test "a decision picked along with the first maturity date is kept" do
    depository = Depository.create!(subtype: "cd", maturity_decision: "withdraw")
    depository.update!(maturity_date: Date.new(2027, 1, 1))

    assert_equal "withdraw", depository.maturity_decision
  end
end
