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

  test "reads a comma decimal transfer amount on an X action" do
    rows = QifParser.parse_investment_transactions(
      "!Type:Invst\nD01/15/2024\nNBuyX\nYACME\nI10,00\nQ10\nT100,00\n$80,50\n^\n"
    )

    assert_equal [ [ "XIn", "80.50" ], [ "Buy", "100.00" ] ], rows.map { |row| [ row.action, row.amount ] }
  end

  test "does not turn a malformed amount into a number" do
    assert_equal [ "12.50" ], amounts("12,50", "1.2.3")
  end

  test "keeps an amount that ends in its decimal mark" do
    assert_equal [ "-12.50", "-100" ], amounts("-12,50", "-100.")
    assert_equal [ "-1234", "100" ], amounts("-1,234", "100.")
    assert_equal [ "-12.50", "1234." ], amounts("-12,50", "1,234.")
    assert_equal [ "-1234." ], amounts("-1.234,")
  end

  test "a share quantity written with a point is settled by price and total" do
    trn = QifParser.parse_investment_transactions("!Type:Invst\nD01/15/2024\nNBuy\nYACME\nI12,50\nQ10.125\nT126,56\n^\n").first

    assert_equal [ "12.50", "10.125", "126.56" ], [ trn.price, trn.qty, trn.amount ]

    trn = QifParser.parse_investment_transactions("!Type:Invst\nD01/15/2024\nNBuy\nYACME\nI2,00\nQ1.234\nT2.468,00\n^\n").first

    assert_equal "1234", trn.qty

    trn = QifParser.parse_investment_transactions("!Type:Invst\nD01/15/2024\nNBuy\nYACME\nI2,00\nQ1.234\nT0,00\n^\n").first

    assert_equal "1234", trn.qty
  end

  test "a trailing minus on a signed CSV column stays negative" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1,234.56")

    assert_equal "-5.00", import.send(:sanitize_number, "5.00\u2212", parentheses_negative: true)
    assert_equal "-5.00", import.send(:sanitize_number, "$5.00 \u2212".b, parentheses_negative: true)
  end

  test "an ASCII trailing minus on a signed CSV column is negative" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1,234.56")

    assert_equal "-5.00", import.send(:sanitize_number, "5.00-", parentheses_negative: true)
    assert_equal "-5.00", import.send(:sanitize_number, "$5.00 -".b, parentheses_negative: true)
    assert_equal "-1234.56", import.send(:sanitize_number, "1,234.56-", parentheses_negative: true)
    assert_equal "", import.send(:sanitize_number, "5,-", parentheses_negative: true)
  end

  test "price notations that end in a dash do not turn an amount negative" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1,234.56")

    [ "500/-", "INR 1,500/-", "100:-", "5.00 USD - Fee" ].each do |value|
      assert_equal "", import.send(:sanitize_number, value, parentheses_negative: true), value
    end
    assert_equal "-5.00", import.send(:sanitize_number, "5.00- EUR", parentheses_negative: true)
    assert_equal "-5.00", import.send(:sanitize_number, "5.00 \u2212\u00A0\u20AC", parentheses_negative: true)
  end

  test "a U+2212 before an unknown suffix leaves the amount unread, not positive" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1,234.56")

    [ "5.00\u2212 kr", "5.00\u2212\u2009\u20AC", "5.00\u2212\u00A5", "(5.00\u2212)" ].each do |value|
      assert_equal "", import.send(:sanitize_number, value, parentheses_negative: true), value
    end
    assert_equal "-5.00", import.send(:sanitize_number, "5.00\u2212 CHF", parentheses_negative: true)
  end

  test "a trailing minus on a trade quantity is a sale" do
    import = families(:dylan_family).imports.create!(
      type: "TradeImport", number_format: "1,234.56", date_format: "%Y-%m-%d", col_sep: ",",
      raw_file_str: "date,ticker,qty,price\n2024-01-15,ACME,10\u2212,2.00\n2024-01-16,ACME,10-,2.00\n",
      date_col_label: "date", ticker_col_label: "ticker", qty_col_label: "qty", price_col_label: "price"
    )

    import.generate_rows_from_csv

    assert_equal [ "-10", "-10" ], import.rows.order(:source_row_number).map { |row| row.qty.to_s }
  end

  test "a QIF amount with a trailing minus is negative" do
    assert_equal [ "-5.00", "-1234.56" ], amounts("5.00-", "1,234.56-")
    assert_equal [ "-5.00" ], amounts("5,00-")
  end

  test "only transaction sections decide the decimal mark" do
    content = "!Type:Memorized\nT-12,50\n^\n!Type:Bank\nD01/15/2024\nT-1,234\nPShop\n^\n"

    assert_equal [ "-1234" ], QifParser.parse(content).map(&:amount)
  end

  test "Indian grouping without a decimal point is not mistaken for a decimal comma" do
    assert_equal [ "123456", "5.00" ], amounts("1,23,456", "5,00")
  end

  test "a trailing U+2212 does not turn a CSV amount into zero" do
    import = families(:dylan_family).imports.create!(type: "YnabImport", number_format: "1,234.56")

    assert_equal "5.00", import.send(:sanitize_number, "5.00\u2212")
  end

  test "a QIF file that starts with a byte order mark keeps its transactions" do
    content = "\uFEFF!Type:Bank\nD01/15/2024\nT-5.00\nPShop\n^\n"

    assert_equal [ "-5.00" ], QifParser.parse(content).map(&:amount)
    assert_equal [ "-5.00" ], QifParser.parse(content.b).map(&:amount)
  end

  test "a byte order mark does not lose the account of an Actual Budget import" do
    import = families(:dylan_family).imports.create!(type: "ActualImport")
    import.update!(raw_file_str: "\uFEFFAccount,Date,Payee,Notes,Category,Amount\nCash,2024-01-15,Shop,,,-5.00\n".b)
    import.generate_rows_from_csv

    assert_equal "Cash", import.rows.first.account
  end

  test "keeps a binary tagged value and its minus sign readable" do
    import = families(:dylan_family).imports.create!(type: "TransactionImport", number_format: "1.234,56")

    assert_equal "-5.00", import.send(:sanitize_number, "\u22125,00 \u20AC".b)
    assert_equal "5.00", import.send(:sanitize_number, "5,00 \u20AC".b)
  end

  test "a column label saved with a byte order mark still finds its column" do
    import = families(:dylan_family).imports.create!(type: "ActualImport")
    import.update_columns(account_col_label: "\uFEFFAccount")

    assert_equal "Account", import.reload.account_col_label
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
