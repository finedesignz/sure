require "test_helper"

class QuickbooksConnectionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper, EntriesTestHelper, QuickbooksTestHelper

  setup do
    @user = users(:family_admin)
    @account = accounts(:depository)
    @connection = quickbooks_connection(accounts: [ @account ])
    @provider = mock
    QuickbooksConnection.any_instance.stubs(:provider).returns(@provider)
  end

  test "refreshes an expiring token once and stores the rotated refresh token" do
    @connection.update!(access_token_expires_at: 1.minute.from_now)
    @provider.expects(:refresh_access_token).with("refresh").once.returns(access_token: "new", refresh_token: "rotated", expires_in: 3600)

    assert_equal %w[new new], Array.new(2) { @connection.with_access_token { |token| token } }
    assert_equal "rotated", @connection.reload.refresh_token
  end

  test "a refused token is replaced and the call repeated once" do
    @provider.expects(:refresh_access_token).returns(access_token: "new", refresh_token: nil, expires_in: 3600)
    used = []

    @connection.with_access_token do |token|
      used << token
      raise Provider::QuickbooksOnline::Error.new("expired", :unauthorized) if token == "access"
    end

    assert_equal %w[access new], used
    assert_equal "refresh", @connection.reload.refresh_token
    assert @connection.connected?
  end

  test "a dead refresh token asks for a new sign-in" do
    @connection.update!(access_token_expires_at: nil)
    @provider.expects(:refresh_access_token).raises(Provider::QuickbooksOnline::Error.new("dead", :invalid_grant))

    assert_raises(Provider::QuickbooksOnline::Error) { @connection.with_access_token { |token| token } }
    assert @connection.reload.requires_update?
  end

  test "disconnecting keeps the record of what was sent" do
    post_something
    @provider.expects(:revoke).with("refresh")

    @connection.disconnect!

    assert @connection.reload.disconnected?
    assert_nil @connection.refresh_token
    assert_equal 1, @connection.postings.count
  end

  test "disconnects even when Intuit cannot be told" do
    @provider.expects(:revoke).raises(Provider::QuickbooksOnline::Error.new("down", :unavailable))

    @connection.disconnect!

    assert @connection.reload.disconnected?
  end

  test "a company something was sent to cannot be swapped for another" do
    post_something
    @provider.expects(:exchange_code).never

    assert_raises(QuickbooksConnection::DifferentCompany) { authorize("999") }
  end

  test "a wrong company can be changed while nothing was sent to it" do
    quickbooks_company.stubs(:exchange_code).returns(access_token: "a", refresh_token: "r", expires_in: 3600)
    @connection.ledger_accounts.create!(source_key: "account:#{@account.id}", remote_id: "1", remote_name: "Old company's")

    authorize("999")

    assert_equal "999", @connection.reload.realm_id
    assert_empty @connection.ledger_accounts
    assert_equal [ @account.id ], @connection.account_ids
  end

  test "a refused company leaves nothing behind" do
    company = quickbooks_company
    company.stubs(:exchange_code).returns(access_token: "a", refresh_token: "r", expires_in: 3600)
    company.home_currency = "CAD"
    company.expects(:revoke).with("r")

    assert_raises(QuickbooksConnection::NotReady) { authorize("999") }
    assert_equal [ "9130000000000001", "access" ], @connection.reload.values_at(:realm_id, :access_token)
  end

  test "a company the new sign-in cannot open is never claimed" do
    company = quickbooks_company
    company.stubs(:exchange_code).returns(access_token: "a", refresh_token: "r", expires_in: 3600)
    company.stubs(:revoke)
    company.stubs(:preferences).raises(Provider::QuickbooksOnline::Error.new("Forbidden", :unauthorized))

    assert_raises(Provider::QuickbooksOnline::Error) { authorize("999") }
    assert_equal "9130000000000001", @connection.reload.realm_id
  end

  test "one company cannot be sent to by two families" do
    quickbooks_company.stubs(exchange_code: { access_token: "a", refresh_token: "r", expires_in: 3600 }, revoke: nil)
    other = QuickbooksConnection.for(families(:empty))

    assert_raises(QuickbooksConnection::CompanyTaken) do
      other.complete_authorization!(user: users(:empty), code: "c", realm_id: @connection.realm_id, redirect_uri: "https://example.com")
    end
    assert_not other.persisted?
  end

  test "another admin who connects again starts with their own choice of accounts" do
    post_something
    quickbooks_company.stubs(:exchange_code).returns(access_token: "a", refresh_token: "r", expires_in: 3600)
    @connection.disconnect!
    @connection.complete_authorization!(user: users(:family_member), code: "c", realm_id: @connection.realm_id, redirect_uri: "https://example.com")

    assert_equal [ users(:family_member), [], 1 ], [ @connection.user, @connection.account_ids, @connection.postings.count ]
  end

  test "a company in another currency is refused" do
    quickbooks_company.home_currency = "CAD"

    error = assert_raises(QuickbooksConnection::NotReady) { @connection.refresh_company! }
    assert_match(/CAD/, error.message)
  end

  test "setup keeps only accounts the member can send and maps only fitting ones" do
    @connection.update!(remote_accounts: [ { "Id" => "7", "Name" => "Bank A", "AccountType" => "Bank" }, { "Id" => "8", "Name" => "Rent", "AccountType" => "Expense" } ])
    key = "account:#{@account.id}"

    assert @connection.update_setup(account_ids: [ @account.id, accounts(:property).id, SecureRandom.uuid ], remote_ids: { key => "8", "account:#{SecureRandom.uuid}" => "7" })
    assert_equal [ @account.id ], @connection.reload.account_ids
    assert_empty @connection.ledger_accounts

    assert @connection.update_setup(remote_ids: { key => "7" })
    assert_equal [ [ key, "7" ] ], @connection.ledger_accounts.pluck(:source_key, :remote_id)

    assert @connection.update_setup(remote_ids: { key => "" })
    assert_empty @connection.ledger_accounts.reload
  end

  test "the first day is needed and cannot move back over what was sent" do
    assert_not @connection.update_setup(start_on: "")
    @connection.reload
    post_something

    assert_not @connection.update_setup(start_on: "2019-01-01")
    assert @connection.reload.update_setup(start_on: "2021-01-01")
  end

  test "a sync logs its counts, and why it stopped" do
    company = quickbooks_company
    @account.entries.destroy_all
    create_transaction(account: @account, name: "Lunch", amount: 10, date: Date.new(2020, 3, 14), category: categories(:food_and_drink))
    company.fail_next("Purchase", :rate_limited, message: "Slow down")

    stopped = @connection.syncs.create!
    assert_enqueued_with(job: QuickbooksSyncJob, args: [ @connection ]) { stopped.perform }
    assert stopped.reload.failed?
    assert_equal "Slow down", stopped.error
    assert_equal 0, stopped.sync_stats["posted"]

    done = @connection.syncs.create!
    done.perform
    assert done.reload.completed?, done.error
    assert_equal 1, done.sync_stats["posted"]
  end

  test "outlives the member who made it, without sending" do
    admin = @user.family.users.create!(email: "books@example.com", password: "Password1!", role: "admin", preferences: { "preview_features_enabled" => true })
    own = @user.family.accounts.create!(name: "Own", balance: 0, currency: "USD", accountable: Depository.new, owner: admin)
    @connection.update!(user: admin, account_ids: [ own.id ])
    assert @connection.ready?

    QuickbooksConnection.connection.execute("DELETE FROM account_shares WHERE user_id = '#{admin.id}'")
    own.destroy!
    admin.destroy!

    assert_not @connection.reload.ready?
  end

  test "stops sending when the member who connected loses the right to" do
    assert @connection.ready?

    @user.update!(role: "member")
    assert_not @connection.reload.ready?

    @user.update!(role: "admin", preferences: @user.preferences.merge("preview_features_enabled" => false))
    assert_not @connection.reload.ready?
  end

  test "the nightly job goes on only with what an admin started" do
    QuickbooksSyncJob.perform_now
    assert_equal 0, @connection.syncs.count

    @connection.syncs.create!(status: "completed")
    QuickbooksSyncJob.perform_now
    assert_equal 2, @connection.syncs.count

    @user.update!(role: "member")
    QuickbooksSyncJob.perform_now
    assert_equal 2, @connection.syncs.count
  end

  private
    def authorize(realm_id)
      @connection.complete_authorization!(user: @user, code: "c", realm_id: realm_id, redirect_uri: "https://example.com")
    end

    def post_something
      @connection.postings.create!(entry_id: SecureRandom.uuid, account_id: @account.id, status: "posted", request_id: SecureRandom.uuid,
                                   resource: "Purchase", kind: "expense", digest: "x", date: Date.current, amount: 1)
    end
end
