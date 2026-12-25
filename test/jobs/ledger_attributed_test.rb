require "test_helper"

class LedgerAttributedTest < ActiveJob::TestCase
  class AddEntryJob < ApplicationJob
    include LedgerAttributed

    def perform(account)
      account.entries.create!(name: "From a job", amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new)
    end
  end

  teardown { Current.reset }

  test "names the user who started the job without signing them in" do
    user = users(:family_admin)
    Current.session = user.sessions.create!
    AddEntryJob.perform_later(accounts(:depository))
    Current.reset

    perform_enqueued_jobs

    assert_equal user, LedgerChange.where(entry_name: "From a job").sole.user
    assert_nil Current.ledger_actor
  end

  test "records nothing for a job no user started" do
    AddEntryJob.perform_later(accounts(:depository))

    perform_enqueued_jobs

    assert_empty LedgerChange.where(entry_name: "From a job")
  end
end
