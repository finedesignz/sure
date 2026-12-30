require "test_helper"

class Money::CurrencyTest < ActiveSupport::TestCase
  setup do
    @currency = Money::Currency.new(:usd)
  end

  test "has many currencies" do
    assert_operator Money::Currency.all.count, :>, 100
  end

  test "can test equality of currencies" do
    assert_equal Money::Currency.new(:usd), Money::Currency.new(:usd)
    assert_not_equal Money::Currency.new(:usd), Money::Currency.new(:eur)
  end

  test "can get metadata about a currency" do
    assert_equal "USD", @currency.iso_code
    assert_equal "United States Dollar", @currency.name
    assert_equal "$", @currency.symbol
    assert_equal 1, @currency.priority
    assert_equal "Cent", @currency.minor_unit
    assert_equal 100, @currency.minor_unit_conversion
    assert_equal 1, @currency.smallest_denomination
    assert_equal ".", @currency.separator
    assert_equal ",", @currency.delimiter
    assert_equal "%u%n", @currency.default_format
    assert_equal 2, @currency.default_precision
  end

  test "step returns the smallest value of the currency" do
    assert_equal 0.01, @currency.step
  end

  test "ethereum uses wei native scale" do
    eth = Money::Currency.new(:eth)
    assert_equal "Ethereum", eth.name
    assert_equal "ETH", eth.iso_code
    assert_equal "Ξ", eth.symbol
    assert_equal "Wei", eth.minor_unit
    assert_equal 1000000000000000000, eth.minor_unit_conversion
    assert_equal 8, eth.default_precision
  end

  test "ethereum step represents display precision" do
    eth = Money::Currency.new(:eth)
    assert_equal 0.00000001, eth.step
  end

  test "ethereum conversion formula: step = 10^-default_precision" do
    eth = Money::Currency.new(:eth)
    expected_step = 1.0 / (10 ** eth.default_precision)
    assert_equal expected_step, eth.step
  end

  test "a stored code without a currency gets a labelled stand-in that converts into nothing" do
    assert_same Money::Currency.new("EUR"), Money::Currency.for_stored_code("EUR")

    amount = Money.new(1234.5, Money::Currency.for_stored_code("XQZ"))
    ExchangeRate.expects(:find_or_fetch_rate).never

    assert_equal "1,234.50 XQZ (unknown currency)", amount.format
    assert_equal amount * 2, amount + amount
    assert_raises(Money::ConversionError) { amount.exchange_to("USD") }
    assert_raises(Money::ConversionError) { amount.exchange_to("USD", custom_rate: 2) }
    assert_raises(Money::Currency::UnknownCurrencyError) { Money.new(1, "XQZ") }
  end
end
