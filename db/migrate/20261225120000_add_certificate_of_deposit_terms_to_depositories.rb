class AddCertificateOfDepositTermsToDepositories < ActiveRecord::Migration[8.1]
  def change
    add_column :depositories, :maturity_date, :date
    add_column :depositories, :apy, :decimal, precision: 6, scale: 3
    add_column :depositories, :maturity_decision, :string, null: false, default: "undecided"

    add_check_constraint :depositories, "apy >= 0 AND apy <= 100", name: "chk_depositories_apy_range"
    add_check_constraint :depositories, "maturity_decision IN ('undecided', 'renew', 'withdraw')",
                         name: "chk_depositories_maturity_decision"
  end
end
