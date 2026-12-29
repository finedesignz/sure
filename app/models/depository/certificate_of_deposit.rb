require "bigdecimal/math"

# The term of a certificate of deposit (a depository with subtype "cd"): when
# it matures, what it yields, and what the holder decided to do then.
module Depository::CertificateOfDeposit
  extend ActiveSupport::Concern

  SUBTYPE = "cd"
  MATURITY_DECISIONS = %w[undecided renew withdraw].freeze

  included do
    validates :apy, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }, allow_nil: true
    validates :maturity_decision, inclusion: { in: MATURITY_DECISIONS }

    # A decision belongs to one maturity date. A new date (a renewed term)
    # starts undecided, or the old answer would silence its alert.
    before_update :reset_maturity_decision,
                  if: -> { maturity_date_in_database && will_save_change_to_maturity_date? && !will_save_change_to_maturity_decision? }

    scope :certificates_of_deposit, -> { where(subtype: SUBTYPE) }
  end

  def certificate_of_deposit?
    subtype == SUBTYPE
  end

  def maturity_undecided?
    maturity_decision == "undecided"
  end

  # Zero on the maturity date, negative after it, nil with no date recorded.
  def days_to_maturity(as_of: Date.current)
    (maturity_date - as_of).to_i if maturity_date
  end

  def matured?(as_of: Date.current)
    maturity_date.present? && maturity_date <= as_of
  end

  # What +balance+ would earn from +as_of+ to maturity. APY is the yield over a
  # 365-day year with compounding included, so the estimate is
  # balance * ((1 + APY) ^ (days / 365) - 1). It assumes the balance and rate
  # stay as they are. Nil when there is nothing to estimate.
  def estimated_interest(balance, as_of: Date.current)
    days = days_to_maturity(as_of: as_of)
    return unless apy && days&.positive? && balance.amount.positive?

    growth = BigMath.exp(BigMath.log(1 + apy / 100, 20) * days / 365, 20)

    Money.new((balance.amount * (growth - 1)).round(balance.currency.default_precision), balance.currency)
  end

  private
    def reset_maturity_decision
      self.maturity_decision = "undecided"
    end
end
