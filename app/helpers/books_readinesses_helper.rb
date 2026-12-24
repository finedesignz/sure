module BooksReadinessesHelper
  # Where the member can look at the rows behind a check, or nil when no list
  # can show them.
  def books_readiness_review_path(key, start_date, end_date)
    case key.to_sym
    when :uncategorized
      transactions_path(q: { categories: [ Category::UNCATEGORIZED_FILTER_VALUE ], start_date: start_date, end_date: end_date })
    when :pending
      transactions_path(q: { status: [ "pending" ], start_date: start_date, end_date: end_date })
    when :unconfirmed_transfers
      auto_matches_path
    end
  end
end
