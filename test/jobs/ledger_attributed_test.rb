require "test_helper"

class LedgerAttributedTest < ActiveJob::TestCase
  class AddEntryJob < ApplicationJob
    include LedgerAttributed

    def perform(account)
      account.entries.create!(name: "From a job", amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new)
    end
  end

  class FlakyJob < ApplicationJob
    include LedgerAttributed
    retry_on IOError, wait: 0, attempts: 2

    def perform(account)
      raise IOError, "busy" if executions == 1

      account.entries.create!(name: "From a retry", amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new)
    end
  end

  teardown { Current.reset }

  test "a retried job keeps its user" do
    user = users(:family_admin)
    Current.session = user.sessions.create!
    FlakyJob.perform_later(accounts(:depository))
    Current.reset

    perform_enqueued_jobs
    perform_enqueued_jobs

    assert_equal user, LedgerChange.where(entry_name: "From a retry").sole.user
  end

  test "names the user who started the job without signing them in" do
    user = users(:family_admin)
    Current.session = user.sessions.create!
    AddEntryJob.perform_later(accounts(:depository))
    Current.reset

    perform_enqueued_jobs

    assert_equal user, LedgerChange.where(entry_name: "From a job").sole.user
    assert_nil Current.ledger_actor
  end

  test "keeps who was impersonating the user" do
    support = users(:sure_support_staff)
    user = users(:family_member)
    session = support.sessions.create!
    session.update!(active_impersonator_session: ImpersonationSession.create!(impersonator: support, impersonated: user, status: "in_progress"))
    Current.session = session
    AddEntryJob.perform_later(accounts(:depository))
    Current.reset

    perform_enqueued_jobs

    change = LedgerChange.where(entry_name: "From a job").sole
    assert_equal user, change.user
    assert_equal support, change.impersonator
  end

  test "covers every job a user can start that changes entries" do
    [
      ImportJob, RevertImportJob, ImportSessionJob, RuleJob, ApplyAllRulesJob, ApplyImmediateRulesJob,
      BayesCategorizeJob, AutoMatchTransfersJob, AssistantResponseJob, Ai::GenerationJob
    ].each do |job|
      assert_includes job.ancestors, LedgerAttributed, "#{job} would leave the user's changes unrecorded"
    end
  end

  test "a saved AI step remembers who started it" do
    Current.session = users(:family_admin).sessions.create!

    job = Ai::GenerationJob.new(:categorize, { run_id: "run", family_id: families(:dylan_family).id })

    assert_equal users(:family_admin).id, job.saved_step[:ledger_actor_id]
  end

  test "records nothing for a job no user started" do
    AddEntryJob.perform_later(accounts(:depository))

    perform_enqueued_jobs

    assert_empty LedgerChange.where(entry_name: "From a job")
  end
end
