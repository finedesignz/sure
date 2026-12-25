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

  test "the rest of the file settles a value that could be read either way" do
    comma = [ "-1.234,56", "12,345", "1.234" ]
    assert_equal [ "-1234.56", "12.345", "1234" ], amounts(*comma)

    point = [ "-1,234.56", "12,345", "1.234" ]
    assert_equal [ "-1234.56", "12345", "1.234" ], amounts(*point)
  end

  test "reads comma decimal quantities and prices in investment records" do
    trn = QifParser.parse_investment_transactions(
      "!Type:Invst\nD01/15/2024\nNBuy\nYACME\nI101,125\nQ0,125\nT12,64\n^\n"
    ).first

    assert_equal [ "101.125", "0.125", "12.64" ], [ trn.price, trn.qty, trn.amount ]
  end

  test "records reinvestments as buys and leaves transfer variants as they were" do
    assert_empty %w[ReinvInt ReinvLg ReinvSh ReinvMd CvrShrt] - QifParser::BUY_LIKE_ACTIONS
    assert_empty %w[CGMid RtrnCap ContribX] - QifParser::INFLOW_TRANSACTION_ACTIONS
    assert_includes QifParser::OUTFLOW_TRANSACTION_ACTIONS, "WithdrwX"
    %w[SellX DivX BuyX].each { |action| assert_not_includes QifParser::TRADE_ACTIONS + QifParser::INFLOW_TRANSACTION_ACTIONS, action }
  end

  test "a byte order mark does not hide the first column" do
    import = families(:dylan_family).imports.create!(type: "YnabImport", number_format: "1,234.56", date_format: "%d/%m/%Y")
    import.update!(raw_file_str: "\uFEFFAccount,Date,Payee,Outflow,Inflow\nCash,15/01/2024,Shop,5.00,0.00\n".b)
    import.generate_rows_from_csv

    assert_equal "Cash", import.rows.first.account
  end

  test "a minus sign typed as U+2212 stays negative in a CSV import" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1 234,56")

    assert_equal "-1234.56", import.send(:sanitize_number, "\u22121 234,56 \u20AC")

    import.amount_type_strategy = "custom_column"
    assert_equal "1234.56", import.send(:sanitize_number, "\u22121 234,56 \u20AC")
  end

  test "a YNAB register written with decimal commas can be read as such" do
    import = families(:dylan_family).imports.create!(type: "YnabImport", number_format: "1.234,56", date_format: "%d/%m/%Y")
    import.update!(raw_file_str: "Account,Date,Payee,Outflow,Inflow\nCash,15/01/2024,Shop,\"1.234,56\u20AC\",\"0,00\u20AC\"\n")
    import.generate_rows_from_csv

    assert_equal BigDecimal("1234.56"), import.rows.first.signed_amount
  end

  private
    def amounts(*written)
      records = written.map { |amount| "D01/15/2024\nT#{amount}\nPShop\n^\n" }.join
      QifParser.parse("!Type:Bank\n#{records}").map(&:amount)
    end
end
