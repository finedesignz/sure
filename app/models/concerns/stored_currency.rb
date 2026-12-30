# For records that can be imported with a currency code Sure does not know:
# their amounts are shown under that code, labelled as unknown, and left out of
# converted totals, instead of failing the page. Include after Monetizable.
module StoredCurrency
  extend ActiveSupport::Concern

  def money_currency
    Money::Currency.for_stored_code(currency) if currency.present?
  end

  private
    def monetizable_currency
      money_currency
    end
end
