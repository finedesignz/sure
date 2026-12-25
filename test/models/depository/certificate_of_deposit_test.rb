require "test_helper"

class Depository::CertificateOfDepositTest < ActiveSupport::TestCase
  setup do
    travel_to Date.new(2026, 3, 1)
    @cd = accounts(:depository).accountable
    @cd.update!(subtype: "cd", maturity_date: Date.new(2027, 3, 1), apy: 5, maturity_decision: "renew")
  end

  test "counts down to maturity" do
    assert_equal 365, @cd.days_to_maturity
    assert_not @cd.matured?

    travel_to Date.new(2027, 3, 1)
    assert_equal 0, @cd.days_to_maturity
    assert @cd.matured?

    @cd.maturity_date = nil
    assert_nil @cd.days_to_maturity
    assert_not @cd.matured?
  end

  test "estimates interest from today to maturity, compounding the APY" do
    balance = Money.new(10_000, "USD")

    assert_equal Money.new(500, "USD"), @cd.estimated_interest(balance)
    # 10000 * (1.05 ** (73 / 365) - 1)
    assert_equal Money.new(BigDecimal("98.06"), "USD"), @cd.estimated_interest(balance, as_of: Date.new(2026, 12, 18))
  end

  test "has no estimate without a rate, a balance or time left" do
    balance = Money.new(10_000, "USD")

    assert_nil @cd.estimated_interest(Money.new(0, "USD"))
    assert_nil @cd.estimated_interest(balance, as_of: Date.new(2027, 3, 1))
    @cd.apy = nil
    assert_nil @cd.estimated_interest(balance)
  end

  test "rejects a rate outside 0 to 100 and an unknown decision" do
    @cd.assign_attributes(apy: 101, maturity_decision: "spend")

    assert_not @cd.valid?
    assert @cd.errors[:apy].any?
    assert @cd.errors[:maturity_decision].any?
  end

  test "the database enforces the same limits" do
    assert_raises(ActiveRecord::StatementInvalid) do
      Depository.transaction(requires_new: true) { @cd.update_column(:apy, -1) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      Depository.transaction(requires_new: true) { @cd.update_column(:maturity_decision, "spend") }
    end
  end

  test "a new maturity date starts undecided unless a decision comes with it" do
    @cd.update!(maturity_date: Date.new(2028, 3, 1))
    assert_equal "undecided", @cd.maturity_decision

    @cd.update!(maturity_date: Date.new(2029, 3, 1), maturity_decision: "withdraw")
    assert_equal "withdraw", @cd.maturity_decision
  end
end
