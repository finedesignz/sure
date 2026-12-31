require "test_helper"

class LedgerAttributedTest < ActiveJob::TestCase
  include EntriesTestHelper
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

  test "account deletion attributes the surviving transfer leg and clears deleted account history" do
    user = users(:family_admin)
    outflow = create_transaction(account: accounts(:depository), amount: 500)
    inflow = create_transaction(account: accounts(:credit_card), amount: -500)
    Transfer.create!(outflow_transaction: outflow.transaction, inflow_transaction: inflow.transaction).confirm!
    Current.session = user.sessions.create!
    inflow.update!(name: "Before deleting")
    DestroyJob.perform_later(inflow.account)
    Current.reset

    perform_enqueued_jobs(only: DestroyJob)

    assert_not Account.exists?(inflow.account_id)
    assert_empty LedgerChange.where(account_id: inflow.account_id)
    change = LedgerChange.where(entry_id: outflow.id).sole
    assert_equal [ "cc_payment", "standard" ], change.field_changes["kind"]
    assert_equal user, change.user
  end

  test "family deletion succeeds when its carried actor is destroyed before accounts" do
    family = Family.create!(name: "Leaving")
    user = users(:family_admin).dup
    user.assign_attributes(family: family, email: "leaving@example.com", password: "Password123!")
    user.save!
    account = family.accounts.create!(name: "Leaving account", balance: 0, currency: "USD", owner: user, accountable: Depository.new)
    other = family.accounts.create!(name: "Other account", balance: 0, currency: "USD", owner: user, accountable: CreditCard.new)
    outflow = create_transaction(account: account, amount: 500)
    inflow = create_transaction(account: other, amount: -500)
    Transfer.create!(outflow_transaction: outflow.transaction, inflow_transaction: inflow.transaction).confirm!
    Current.session = user.sessions.create!
    DestroyJob.perform_later(family)
    Current.reset

    perform_enqueued_jobs(only: DestroyJob)

    assert_not Family.exists?(family.id)
    assert_empty LedgerChange.where(family_id: family.id)
  end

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
      BayesCategorizeJob, AutoMatchTransfersJob, AssistantResponseJob, Ai::GenerationJob,
      DestroyJob, SophtronTransactionsReprocessJob, SyncPropertyValuationsJob, TradeRepublicRepairJob,
      FinancekitPurgeJob, BackfillRecurringHistoryJob,
      ApplyRulesJob,
      DataCacheClearJob,
      SyncAllProvidersJob,
      SimplefinConnectionUpdateJob,
      SnaptradeFollowUpSyncJob,
      SophtronInitialLoadJob,
      SophtronRefreshPollJob,
      PlaidFollowUpSyncJob,
      PlaidTransactionsRefreshJob,
      PlaidTransactionsRefreshPollJob,
      PlaidTransactionsRefreshFollowUpSyncJob,
      PlaidTransactionsRefreshAllJob,
      WiseItem::ProcessLinkedAccountJob, MarketDataResetJob, SnaptradeActivitiesFetchJob,
      QuestradeActivitiesFetchJob, IndexaCapitalActivitiesFetchJob, EntryScheduledSyncJob,
      ProcessPdfJob
    ].each do |job|
      assert_includes job.ancestors, LedgerAttributed, "#{job} would leave the user's changes unrecorded"
    end
  end

  test "a sync a user asked for names them on what it and its children write" do
    user = users(:family_admin)
    account = accounts(:depository)
    Current.session = user.sessions.create!
    sync = account.family.syncs.create!
    Current.reset
    Family::Syncer.any_instance.stubs(:perform_sync).with do
      account.entries.create!(name: "From a sync", amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new)
      account.syncs.create!(parent: sync)
    end
    Family::Syncer.any_instance.stubs(:perform_post_sync)

    sync.perform

    assert_equal user, LedgerChange.where(entry_name: "From a sync").sole.user
    assert_equal user.id, sync.children.sole.data["ledger_actor_id"]
  end

  test "the post-sync of a parent uses the parent's requester, not the last child's" do
    user = users(:family_admin)
    account = accounts(:depository)
    parent = account.family.syncs.create!(status: :syncing)
    Current.session = user.sessions.create!
    child = account.syncs.create!(parent: parent, status: :pending)
    Current.reset
    write = ->(name) { account.entries.create!(name: name, amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new) }
    Account::Syncer.any_instance.stubs(:perform_sync)
    Account::Syncer.any_instance.stubs(:perform_post_sync).with { write.call("Child post-sync") }
    Family::Syncer.any_instance.stubs(:perform_post_sync).with { write.call("Parent post-sync") }

    child.perform

    assert_equal user, LedgerChange.where(entry_name: "Child post-sync").sole.user
    assert_empty LedgerChange.where(entry_name: "Parent post-sync")
    assert parent.reload.completed?
  end

  test "cancelling someone's request does not credit the canceller with another sync's work" do
    account = accounts(:depository)
    parent = account.family.syncs.create!(status: :syncing)
    child = account.syncs.create!(parent: parent, status: :pending)
    Family::Syncer.any_instance.stubs(:perform_post_sync).with do
      account.entries.create!(name: "Parent post-sync", amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new)
    end
    Current.session = users(:family_admin).sessions.create!

    child.request_cancel!

    assert parent.reload.completed? || parent.failed?
    assert_empty LedgerChange.where(entry_name: "Parent post-sync")
  end

  test "a full resync keeps the requester of the sync it replaces" do
    user = users(:family_admin)
    account = accounts(:depository)
    Current.session = user.sessions.create!
    sync = account.syncs.create!(window_start_date: 1.week.ago.to_date)
    Current.reset
    Account::Syncer.any_instance.stubs(:perform_sync).with { sync.update_columns(full_resync_requested: true) }
    Account::Syncer.any_instance.stubs(:perform_post_sync)

    sync.perform

    resync = account.syncs.where.not(id: sync.id).ordered.first
    assert_equal user.id, resync.data["ledger_actor_id"]
  end

  test "work a post-sync defers to the commit keeps the requester" do
    user = users(:family_admin)
    account = accounts(:depository)
    Current.session = user.sessions.create!
    sync = account.syncs.create!
    Current.reset
    Account::Syncer.any_instance.stubs(:perform_sync)
    Account::Syncer.any_instance.stubs(:perform_post_sync).with do
      ActiveRecord.after_all_transactions_commit do
        account.entries.create!(name: "Deferred", amount: 1, currency: "USD", date: Date.current, entryable: Transaction.new)
      end
      true
    end

    sync.perform

    assert_equal user, LedgerChange.where(entry_name: "Deferred").sole.user
  end

  test "work started without the user asking carries nobody" do
    Current.session = users(:family_admin).sessions.create!

    sync, job = LedgerAttributed.unattended do
      sync = accounts(:depository).syncs.create!
      [ sync, ApplyRulesJob.new(families(:dylan_family)) ]
    end

    assert_nil sync.data
    assert_nil job.ledger_actor_id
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
