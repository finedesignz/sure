require "csv"

# The unanswered questions, one row each with enough about the transaction to be
# answered by someone who can't open the app.
class Transaction::QuestionCsv
  HEADERS = %w[number date account name category amount currency question].freeze

  def initialize(questions)
    @questions = questions
  end

  def generate
    CSV.generate do |csv|
      csv << HEADERS

      @questions.each.with_index(1) do |question, number|
        entry = question.entry

        csv << CsvSanitizer.sanitize_row([
          number,
          entry.date.iso8601,
          entry.account.name,
          entry.name,
          question.txn.category&.name,
          # Signed the way the app shows it: money out is negative.
          (-entry.amount).to_s("F"),
          entry.currency,
          question.question
        ])
      end
    end
  end
end
