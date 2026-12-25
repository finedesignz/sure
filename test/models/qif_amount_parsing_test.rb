require "test_helper"

class QifAmountParsingTest < ActiveSupport::TestCase
  test "reads amounts written with a decimal comma" do
    {
      "-1.234,56" => "-1234.56", "-12,50" => "-12.50", "-1 000,00" => "-1000.00", "+45.00" => "45.00",
      "1.234.567,8" => "1234567.8", "0,1234" => "0.1234", "\u22125,00" => "-5.00"
    }.each do |written, expected|
      assert_equal [ expected ], amounts(written), written
    end
  end

  test "keeps reading amounts written with a decimal point" do
    {
      "-28,500.00" => "-28500.00", "1,234" => "1234", "1,23,456.00" => "123456.00",
      "1,234,567" => "1234567", "-99.00" => "-99.00", "500" => "500", ".50" => ".50"
    }.each do |written, expected|
      assert_equal [ expected ], amounts(written), written
    end
  end

  test "treats extended investment actions like their base action" do
    buys = %w[BuyX CoverX ReinvInt ReinvLg ReinvSh ReinvMd]
    sells = %w[SellX ShtSellX]
    inflows = %w[DivX IntIncX CGLongX CGShortX CGMid CGMidX MiscIncX RtrnCap RtrnCapX ContribX]
    outflows = %w[WithdrwX MiscExpX]

    assert_empty buys - QifParser::BUY_LIKE_ACTIONS
    assert_empty sells - QifParser::SELL_LIKE_ACTIONS
    assert_empty inflows - QifParser::INFLOW_TRANSACTION_ACTIONS
    assert_empty outflows - QifParser::OUTFLOW_TRANSACTION_ACTIONS
  end

  test "a minus sign typed as U+2212 stays negative in a CSV import" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1 234,56")

    assert_equal "-1234.56", import.send(:sanitize_number, "\u22121 234,56 \u20AC")
  end

  test "a YNAB register written with decimal commas can be read as such" do
    import = families(:dylan_family).imports.create!(type: "YnabImport", number_format: "1.234,56", date_format: "%d/%m/%Y")
    import.update!(raw_file_str: "Account,Date,Payee,Outflow,Inflow\nCash,15/01/2024,Shop,\"1.234,56\u20AC\",\"0,00\u20AC\"\n")
    import.generate_rows_from_csv

    assert_equal BigDecimal("1234.56"), import.rows.first.signed_amount
  end

  private
    def amounts(written)
      QifParser.parse("!Type:Bank\nD01/15/2024\nT#{written}\nPShop\n^\n").map(&:amount)
    end
end
