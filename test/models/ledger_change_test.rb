require "test_helper"

class LedgerChangeTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @user = users(:family_admin)
    @account = accounts(:depository)
    Current.session = nil
  end

  teardown { Current.reset }

  test "history capture does not lock account family or actor rows" do
    entry = entries(:transaction)
    Current.ledger_actor = @user
    Current.ledger_impersonator = users(:sure_support_staff)
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    connection = PG.connect(config.slice(:host, :port, :password).merge(dbname: config[:database], user: config[:username]))
    begin
      connection.exec("BEGIN")
      connection.exec("SET LOCAL lock_timeout = '500ms'")
      [ @account, @family, @user, Current.ledger_impersonator ].each do |record|
        connection.exec_params("SELECT id FROM #{record.class.table_name} WHERE id = $1 FOR UPDATE", [ record.id ])
      end
      ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '250ms'")
      entry.update!(name: "Edited while parent rows are locked")
      assert_equal @user, LedgerChange.where(entry_id: entry.id).sole.user
    ensure
      connection.exec("ROLLBACK")
      connection.close
    end
  end

  test "records a signed-in user adding, editing and removing an entry" do
    sign_in_as @user
    entry = create_transaction(account: @account, amount: 100, name: "Rent")
    entry.update!(amount: 120)
    entry.destroy!

    changes = LedgerChange.where(entry_id: entry.id).order(:created_at)

    assert_equal %w[added edited removed], changes.map(&:action)
    assert_equal [ @user ] * 3, changes.map(&:user)
    assert_equal [ "100.0", "120.0" ], changes.second.field_changes["amount"]
    assert_nil changes.second.closed_through
  end

  test "shows stored amounts as whole currency units" do
    entry = create_transaction(account: @account, amount: 100)
    sign_in_as @user
    entry.update!(amount: 125.5)

    change = LedgerChange.where(entry_id: entry.id).sole
    before = change.field_changes.dig("amount", 0)

    assert_equal "-$125.50", change.display_amount.format
    assert_equal "-$100.00", change.display_amount(BigDecimal(before)).format
  end

  test "records category names when a transaction is recategorized" do
    entry = create_transaction(account: @account)
    sign_in_as @user

    entry.update!(entryable_attributes: { id: entry.entryable_id, category_id: categories(:food_and_drink).id })

    change = LedgerChange.where(entry_id: entry.id).sole
    assert_equal [ nil, categories(:food_and_drink).name ], change.field_changes["category"]
  end

  test "ignores edits that do not change the books" do
    entry = create_transaction(account: @account)
    sign_in_as @user

    assert_no_difference -> { LedgerChange.count } do
      entry.update!(notes: "Paid by check")
    end
  end

  test "records nothing unattended while the books are open" do
    assert_no_difference -> { LedgerChange.count } do
      entry = create_transaction(account: @account)
      entry.update!(amount: 5)
      entry.destroy!
    end
  end

  test "marks unattended changes to a closed period" do
    closed_on = 1.month.ago.to_date
    @family.update!(books_closed_on: closed_on)

    closed = create_transaction(account: @account, date: closed_on)
    open = create_transaction(account: @account, date: closed_on + 1)

    assert_equal closed_on, LedgerChange.where(entry_id: closed.id).sole.closed_through
    assert_empty LedgerChange.where(entry_id: open.id)
  end

  test "sees books closed after the account's family was loaded" do
    @account.family
    Family.where(id: @family.id).update_all(books_closed_on: Date.current)

    entry = create_transaction(account: @account)

    assert_equal Date.current, LedgerChange.where(entry_id: entry.id).sole.closed_through
  end

  test "marks an entry moved out of a closed period" do
    closed_on = 1.month.ago.to_date
    entry = create_transaction(account: @account, date: closed_on - 1)
    @family.update!(books_closed_on: closed_on)

    Entry.find(entry.id).update!(date: Date.current)

    assert_equal closed_on, LedgerChange.where(entry_id: entry.id).sole.closed_through
  end

  test "records transactions recategorized in bulk" do
    category = categories(:food_and_drink)
    entry = create_transaction(account: @account, category: category)
    sign_in_as @user

    Transaction.reassign_category!(Transaction.where(id: entry.entryable_id), nil)

    change = LedgerChange.where(entry_id: entry.id).sole
    assert_equal [ category.name, nil ], change.field_changes["category"]
  end

  test "marks stale pending entries excluded in a closed period" do
    @family.update!(books_closed_on: Date.current)
    entry = create_transaction(account: @account, date: 30.days.ago.to_date)
    entry.transaction.update!(extra: { "plaid" => { "pending" => true } })

    Entry.auto_exclude_stale_pending(account: @account)

    change = LedgerChange.where(entry_id: entry.id).edited.sole
    assert_equal [ false, true ], change.field_changes["excluded"]
    assert_equal Date.current, change.closed_through
  end

  test "records entries created by a file import" do
    @family.update!(books_closed_on: Date.new(2024, 12, 31))
    import = imports(:transaction)
    import.update!(
      account: @account,
      raw_file_str: "date,name,amount\n01/01/2024,Backdated row,100\n",
      date_col_label: "date", amount_col_label: "amount", name_col_label: "name", date_format: "%m/%d/%Y"
    )
    import.generate_rows_from_csv

    import.reload.publish

    change = LedgerChange.where(entry_id: import.entries.sole.id).sole
    assert_equal "added", change.action
    assert_equal Date.new(2024, 12, 31), change.closed_through
  end

  test "keeps the name of a user who has since been removed" do
    member = users(:family_member)
    sign_in_as member
    entry = create_transaction(account: @account)
    Current.reset

    member.destroy!

    change = LedgerChange.where(entry_id: entry.id).sole
    assert_nil change.user
    assert_equal "Jakob Dylan", change.user_name
  end

  test "history stays with its family when the account moves" do
    sign_in_as @user
    entry = create_transaction(account: @account)

    @account.update_columns(family_id: users(:empty).family_id, owner_id: users(:empty).id)

    assert_empty LedgerChange.visible_to(users(:empty)).where(entry_id: entry.id)
  end

  test "records nothing when a whole account is deleted" do
    account = @family.accounts.create!(name: "Temporary", balance: 0, currency: "USD", owner: @user, accountable: Depository.new)
    create_transaction(account: account)
    sign_in_as @user

    assert_no_difference -> { LedgerChange.count } do
      account.destroy!
    end
  end

  test "deleting an account does not record its entries as removed" do
    account = @family.accounts.create!(name: "Temporary", balance: 0, currency: "USD", owner: @user, accountable: Depository.new)
    create_transaction(account: account)
    sign_in_as @user

    LedgerChange.expects(:capture).never

    account.destroy!
  end

  test "bulk capture reads the closing date once per batch" do
    entries = 3.times.map { create_transaction(account: @account) }
    sign_in_as @user

    queries = []
    subscriber = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("books_closed_on") }

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      ActiveRecord::Base.uncached { LedgerChange.capture_entries(entries.map(&:id), action: "edited") }
    end

    assert_equal 1, queries.size
  end

  test "records a split import, the parent and each line" do
    import = QifImport.create!(family: @family, account: @account)
    import.update!(raw_file_str: <<~QIF)
      !Type:Bank
      D1/ 1'24
      U-150.00
      T-150.00
      PHardware store
      SHome
      $-100.00
      SSupplies
      $-50.00
      ^
    QIF
    import.generate_rows_from_csv
    import.sync_mappings
    sign_in_as @user

    import.import!

    parent = import.entries.find_by!(name: "Hardware store", parent_entry_id: nil)
    added = LedgerChange.added.where(entry_id: [ parent.id, *parent.child_entries.ids ])

    assert_equal 2, parent.child_entries.count
    assert_equal 3, added.count
    assert_equal [ @user ], added.map(&:user).uniq
  end

  test "records a bank sync only when it writes into a closed period" do
    @family.update!(books_closed_on: Date.new(2026, 6, 30))
    adapter = Account::ProviderImportAdapter.new(@account)
    sync = ->(id, date, amount) {
      adapter.import_transaction(external_id: id, amount: amount, currency: "USD", date: date, name: "Card", source: "plaid")
    }

    open_entry = sync.call("open", Date.new(2026, 7, 1), 10)
    late_entry = sync.call("late", Date.new(2026, 6, 15), 20)
    sync.call("late", Date.new(2026, 6, 15), 25)

    assert_empty LedgerChange.where(entry_id: open_entry.id)

    changes = LedgerChange.where(entry_id: late_entry.id).order(:created_at)
    assert_equal %w[added edited], changes.map(&:action)
    assert_equal [ Date.new(2026, 6, 30) ] * 2, changes.map(&:closed_through)
    assert_equal [ nil, nil ], changes.map(&:user)
  end

  test "an old entry without a currency or date can still be removed" do
    entry = create_transaction(account: @account)
    entry.update_columns(currency: nil, date: nil)
    @family.update!(books_closed_on: Date.current)
    sign_in_as @user

    entry.reload.destroy!

    change = LedgerChange.removed.where(entry_id: entry.id).sole
    assert_equal [ @account.currency, entry.created_at.to_date ], [ change.currency, change.entry_date ]
  end

  test "deleting or merging a category records each old name" do
    category = categories(:food_and_drink)
    replacement = @family.categories.create!(name: "Meals", color: "#000000")
    entry = create_transaction(account: @account, category: category)
    sign_in_as @user
    old_name = category.name

    category.replace_and_destroy!(replacement)

    assert_equal [ old_name, "Meals" ], LedgerChange.edited.where(entry_id: entry.id).sole.field_changes["category"]
  end

  test "a financial data reset removes the history with the accounts" do
    Provider::Registry.stubs(:plaid_provider_for_region).returns(nil)
    sign_in_as @user
    entry = create_transaction(account: @account)
    @family.update!(books_closed_on: Date.current)

    Family::FinancialDataReset.new(family: @family, dry_run: false, confirmed: true).call

    assert_empty LedgerChange.where(family_id: @family.id)
    assert_not Entry.exists?(entry.id)
  end

  test "deleting a family removes its history" do
    family = Family.create!(name: "Leaving")
    account = family.accounts.create!(name: "Theirs", balance: 0, currency: "USD", accountable: Depository.new)
    family.update!(books_closed_on: Date.current)
    create_transaction(account: account)

    assert_difference -> { LedgerChange.where(family_id: family.id).count }, -1 do
      family.destroy!
    end
  end

  test "rows cannot be edited or deleted" do
    sign_in_as @user
    entry = create_transaction(account: @account)
    change = LedgerChange.where(entry_id: entry.id).sole

    assert_raises(ActiveRecord::ReadOnlyRecord) { change.update!(entry_name: "Other") }
    assert_raises(ActiveRecord::ReadOnlyRecord) { change.destroy! }
  end

  test "closing date cannot be in the future" do
    @family.books_closed_on = Date.current + 1

    assert_not @family.valid?
    assert_includes @family.errors.attribute_names, :books_closed_on
  end

  private
    def sign_in_as(user)
      Current.session = user.sessions.create!
    end
end
