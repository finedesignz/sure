require "csv"

# The list of what is still owed, one self-contained row per transaction.
class Transaction::ReimbursementCsv
  HEADERS = %w[date account name category amount currency owed_by notes].freeze

  def initialize(reimbursements)
    @reimbursements = reimbursements
  end

  def generate
    CSV.generate do |csv|
      csv << HEADERS

      @reimbursements.each do |reimbursement|
        entry = reimbursement.entry

        csv << CsvSanitizer.sanitize_row([
          entry.date.iso8601,
          entry.account.name,
          entry.name,
          reimbursement.txn.category&.name,
          entry.amount.to_s("F"),
          entry.currency,
          reimbursement.owed_by,
          entry.notes
        ])
      end
    end
  end
end
