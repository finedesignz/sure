module BooksReadinessesHelper
  # Where the member can look at the rows behind a check, or nil when no list
  # can show them.
  def books_readiness_review_path(readiness, key)
    period = { books_check: 1, start_date: readiness.start_date, end_date: readiness.end_date }

    case key
    when :uncategorized
      transactions_path(q: period.merge(categories: [ Category::UNCATEGORIZED_FILTER_VALUE ], status: [ "confirmed" ]))
    when :pending
      transactions_path(q: period.merge(status: [ "pending" ]))
    when :unconfirmed_transfers
      auto_matches_path(period)
    end
  end
end
