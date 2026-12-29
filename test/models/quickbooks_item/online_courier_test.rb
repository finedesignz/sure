require "test_helper"

class QuickbooksItem::OnlineCourierTest < ActiveSupport::TestCase
  include QuickbooksTestHelper

  # Stands in for a QuickBooks company: keeps what is created, answers lookups,
  # and honors request ids as Intuit documents them.
  class FakeCompany
    attr_reader :records, :requests
    attr_accessor :preferences, :before_create, :after_create, :before_query

    def initialize(accounts: [])
      @records = Hash.new { |hash, entity| hash[entity] = [] }
      @requests = []
      @answers = {}
      @preferences = {}
      accounts.each { |account| add("Account", account) }
    end

    def query_all(_token, _realm, entity, where:)
      @requests << [ :query, entity, where ]
      found = records[entity].dup
      before_query&.call(entity)
      found
    end

    def create(_token, _realm, entity, body, request_id: nil)
      @requests << [ :create, entity, body, request_id ]
      before_create&.call(entity)
      record = (request_id && @answers[request_id]) || add(entity, JSON.parse(body))
      @answers[request_id] = record if request_id
      after_create&.call(entity)
      record
    end

    def add(entity, attributes)
      parent = records["Account"].find { |account| account["Id"] == attributes.dig("ParentRef", "value") }
      name = [ parent && parent["FullyQualifiedName"], attributes["Name"] ].compact.join(":")
      record = { "Id" => (records.values.sum(&:size) + 1).to_s, "Active" => true, "FullyQualifiedName" => name }.merge(attributes)
      records[entity] << record
      record
    end

    def forget_request_ids = @answers.clear

    def money = records.except("Account").values.flatten
  end

  setup do
    @item = create_quickbooks_item(access_token_expires_at: 1.month.from_now)
    @company = FakeCompany.new
    company = @company
    api = Object.new
    api.define_singleton_method(:query_all) { |*args, **options| company.query_all(*args, **options) }
    api.define_singleton_method(:create) { |*args, **options| company.create(*args, **options) }
    api.define_singleton_method(:preferences) { |*| company.preferences }
    Provider::QuickbooksOnline.stubs(:new).returns(api)
  end

  test "posts each kind as the record QuickBooks has for it" do
    create_settled_transaction(amount: 12.5, name: "Lunch", merchant: merchants(:netflix))
    create_settled_transaction(amount: -900, name: "Pay")
    create_settled_transaction(account: accounts(:credit_card), amount: 40)
    create_settled_transaction(account: accounts(:credit_card), amount: -8)
    create_settled_transfer(amount: 250)

    deliver

    assert_equal 5, @item.postings.sent.count
    cash, charge, refund = @company.records["Purchase"].sort_by { |purchase| purchase.dig("Line", 0, "Amount") }.then { |list| [ list[1], list[2], list[0] ] }
    assert_equal [ "Cash", nil, "#{merchants(:netflix).name} - Lunch" ], cash.values_at("PaymentType", "Credit", "PrivateNote")
    assert_equal account_id("Checking Account"), cash.dig("AccountRef", "value")
    assert_equal account_id("Food & Drink"), cash.dig("Line", 0, "AccountBasedExpenseLineDetail", "AccountRef", "value")
    assert_equal [ "CreditCard", nil ], charge.values_at("PaymentType", "Credit")
    assert_equal [ "CreditCard", true ], refund.values_at("PaymentType", "Credit")

    deposit = @company.records["Deposit"].sole
    assert_equal account_id("Checking Account"), deposit.dig("DepositToAccountRef", "value")
    assert_equal 900.0, deposit.dig("Line", 0, "Amount")

    # A card payment: the card is owed less, the bank account holds less.
    lines = @company.records["JournalEntry"].sole["Line"].to_h { |line| line["JournalEntryLineDetail"].then { |detail| [ detail["PostingType"], detail.dig("AccountRef", "value") ] } }
    assert_equal({ "Debit" => account_id("Credit Card"), "Credit" => account_id("Checking Account") }, lines)
  end

  test "moves money between bank accounts as a Transfer" do
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)
    create_settled_transfer(to: accounts(:connected))

    deliver

    transfer = @company.records["Transfer"].sole
    assert_equal [ account_id("Checking Account"), account_id("Plaid Depository Account") ],
                 [ transfer.dig("FromAccountRef", "value"), transfer.dig("ToAccountRef", "value") ]
  end

  test "sends nothing twice, however often it runs" do
    create_settled_transaction

    3.times { deliver }

    assert_equal 1, @company.money.size
  end

  test "an answer lost on the way does not post twice" do
    create_settled_transaction(amount: 10)
    create_settled_transaction(amount: -10)
    2.times do |round|
      @company.after_create = ->(entity) { raise no_answer unless entity == "Account" }
      assert_raises(Provider::QuickbooksOnline::Error) { travel(round.hours) { deliver } }
    end
    assert_equal 2, @company.money.size

    @company.after_create = nil
    travel(1.day) { deliver }

    assert_equal 2, @company.money.size
    assert_equal 2, @item.postings.sent.count
    assert_equal @company.money.map { |record| record["Id"] }.sort, @item.postings.pluck(:remote_id).sort
  end

  test "a request that never arrived is repeated unchanged" do
    entry = create_settled_transaction(amount: 10)
    @company.before_create = ->(entity) { raise no_answer unless entity == "Account" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    entry.update!(amount: 11)

    @company.before_create = nil
    travel(1.day) { deliver }

    first, second = @company.requests.select { |request| request[0] == :create && request[1] == "Purchase" }
    assert_equal first, second
    assert_equal 10.0, @company.money.sole.dig("Line", 0, "Amount")
  end

  test "after a few days only the member has a request repeated" do
    create_settled_transaction
    @company.before_create = ->(entity) { raise Provider::QuickbooksOnline::Error.new("Timeout", :no_answer) unless entity == "Account" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.before_create = nil

    travel 4.days do
      deliver
      posting = @item.postings.needs_attention.sole
      assert_empty @company.money

      @item.outbox.retry!(posting)
      deliver
      assert posting.reload.sent?
      assert_equal 1, @company.money.size
    end
  end

  test "a record that could be the lost one, edited, is for the member to judge" do
    create_settled_transaction(amount: 10)
    @company.after_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.after_create = nil
    @company.forget_request_ids
    @company.records["Purchase"].sole["DocNumber"] = "1234"

    travel(1.day) { deliver }

    assert_equal 1, @company.money.size
    assert_equal [ @item.postings.sole ], @item.postings.needs_attention
  end

  test "looks for a deposit a month around its date" do
    entry = create_settled_transaction(amount: -10)
    @company.after_create = ->(entity) { raise no_answer if entity == "Deposit" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.after_create = nil

    travel(1.day) { deliver }
    where = @company.requests.select { |request| request[0] == :query }.last[2]
    assert_equal "TxnDate >= '#{(entry.date - 31).iso8601}' and TxnDate <= '#{(entry.date + 31).iso8601}'", where
    assert @item.postings.sole.sent?
  end

  test "finds a lost record someone added a remark to" do
    create_settled_transaction(amount: -900)
    @company.after_create = ->(entity) { raise no_answer if entity == "Deposit" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.after_create = nil
    @company.forget_request_ids
    @company.records["Deposit"].sole["PrivateNote"] += " - checked by Ann"

    travel(1.day) { deliver }
    assert_equal 1, @company.money.size
    assert @item.postings.sole.sent?
  end

  test "sending switched off during the lookup repeats nothing" do
    create_settled_transaction(amount: 10)
    @company.before_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.before_create = nil
    @company.define_singleton_method(:query_all) do |*, **|
      QuickbooksItem.sole.update!(sending_enabled: false)
      []
    end

    travel(1.day) { deliver }
    assert_empty @company.money
    assert @item.postings.sole.sending?
  end

  test "a posting the member settles during the lookup is not sent again" do
    create_settled_transaction(amount: 10)
    @company.before_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.before_create = nil
    @item.outbox.retry!(@item.postings.sole)
    @company.define_singleton_method(:query_all) do |*, **|
      QuickbooksItem.sole.outbox.settle!(QuickbooksPosting.sole)
      []
    end

    travel(1.day) { deliver }
    assert_empty @company.money
    assert @item.postings.sole.sent?
  end

  test "keeps a posting the member settles while its repeat is refused for an account" do
    create_settled_transaction(amount: 10)
    @company.after_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.after_create = nil
    @company.forget_request_ids
    @company.records["Purchase"].sole.merge!("DocNumber" => "1234", "TotalAmt" => 11)
    @company.records["Account"].each { |account| account["FullyQualifiedName"] = "Merged #{account["Id"]}" }
    @company.before_create = lambda do |entity|
      next unless entity == "Purchase"

      @company.before_create = nil
      @item.outbox.settle!(QuickbooksPosting.sole)
      raise refusal("610")
    end

    travel(1.day) { 2.times { deliver } }
    assert_equal 1, @company.money.size
    assert @item.postings.sole.sent?
  end

  test "holds what posts to an account in another currency" do
    create_settled_transaction
    @company.add("Account", "Name" => accounts(:depository).name, "AccountType" => "Bank", "CurrencyRef" => { "value" => "EUR" })

    deliver
    assert_empty @company.money
    assert_match "EUR", @item.mappings.where.not(problem: nil).sole.problem
  end

  test "creates no account for one the member just switched off" do
    create_settled_transaction
    @company.define_singleton_method(:query_all) do |*, **|
      QuickbooksItem.sole.update_settings({}, account_ids: [ Account.find_by!(accountable_type: "CreditCard").id ])
      []
    end

    deliver
    assert_empty @company.records["Account"]
    assert_empty @item.postings
  end

  test "creates no account once sending is switched off" do
    create_settled_transaction
    @company.define_singleton_method(:query_all) do |*, **|
      QuickbooksItem.sole.update!(sending_enabled: false)
      []
    end

    deliver
    assert_empty @company.records["Account"]
    assert_empty @item.postings
  end

  test "a lookup that keeps failing ends with the member" do
    create_settled_transaction
    @company.before_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.stubs(:query_all).raises(no_answer)

    20.times { |day| travel_to((day + 1).days.from_now) { deliver rescue nil } }
    assert_equal QuickbooksItem::Outbox::MAX_ATTEMPTS, @item.postings.sole.attempts
    assert_equal [ @item.postings.sole ], @item.postings.needs_attention
  end

  # The first sending was stored, then edited in QuickBooks, so it isn't found.
  [ "6000", "610" ].each do |code|
    test "a repeat refused with #{code} never frees what the first sending may have stored" do
      create_settled_transaction
      @company.after_create = ->(entity) { raise no_answer if entity == "Purchase" }
      assert_raises(Provider::QuickbooksOnline::Error) { deliver }
      @company.after_create = nil
      @company.forget_request_ids
      @company.records["Purchase"].sole.merge!("DocNumber" => "1234", "TotalAmt" => 11)
      @company.records["Account"].each { |account| account["FullyQualifiedName"] = "Merged #{account["Id"]}" }
      posting = @item.postings.sole
      @item.outbox.retry!(posting)
      @company.before_create = ->(entity) { raise refusal(code) if entity == "Purchase" }

      deliver

      assert posting.reload.sending?
      assert_equal QuickbooksItem::Outbox::REPEAT_REFUSED, posting.error_code
      @company.before_create = nil
      travel(1.day + 1.minute) { deliver }
      assert_equal 1, @company.money.size
      assert_equal [ posting ], @item.postings.reload.to_a
    end
  end

  test "keeps an account id found under an old name off a renamed mapping" do
    create_settled_transaction
    mapping = @item.chart.for_account(accounts(:depository))
    @company.add("Account", { "Name" => mapping.remote_name, "AccountType" => "Bank" })
    renamed = false
    @company.before_query = lambda do |entity|
      next if renamed || entity != "Account"

      renamed = true
      QuickbooksMapping.find(mapping.id).update!(remote_name: "Operating")
    end

    deliver
    deliver

    assert_equal account_id("Operating"), mapping.reload.remote_id
    assert_equal account_id("Operating"), @company.records["Purchase"].sole.dig("AccountRef", "value")
  end

  test "logs a lost sign-in in the member's words, not Intuit's" do
    create_settled_transaction
    @company.before_query = ->(_entity) { raise Provider::QuickbooksOnline::Error.new("QuickBooks refused the sign-in (invalid_grant)", :invalid_grant) }

    assert_raises(Provider::QuickbooksOnline::Error) { QuickbooksItem::Syncer.new(QuickbooksItem.find(@item.id)).perform_sync(nil) }

    assert_equal I18n.t("quickbooks_items.sign_in_lost"), @item.logs.where(event: "sync_failed").sole.message
  end

  test "posts no transfer against an income or expense account" do
    clearing = @item.chart.for_key(QuickbooksMapping::TRANSFER_CLEARING)
    @company.add("Account", { "Name" => clearing.remote_name, "AccountType" => "Income" })
    create_settled_transaction(category: nil).entryable.update!(kind: "funds_movement")

    deliver

    assert_match "Income", clearing.reload.problem
    assert_empty @company.money
  end

  test "an account gone since it was found holds what posts to it" do
    create_settled_transaction(name: "First")
    deliver
    category = @item.mappings.find_by!(kind: "expense", key: QuickbooksMapping.key_for(categories(:food_and_drink)))
    @company.records["Account"].find { |account| account["Id"] == category.remote_id }["Active"] = false
    @company.before_create = ->(entity) { raise refusal("610") if entity == "Purchase" }
    2.times { |index| create_settled_transaction(name: "Later #{index}") }

    deliver
    assert_match "inactive", category.reload.problem
    assert_equal({ "sent" => 1 }, @item.postings.group(:status).count)
    assert_equal 2, @item.reload.planner.waiting[:account_problem]
  end

  test "an account replaced since it was found is used from then on" do
    create_settled_transaction(name: "First")
    deliver
    category = @item.mappings.find_by!(key: QuickbooksMapping.key_for(categories(:food_and_drink)))
    old = @company.records["Account"].find { |account| account["Id"] == category.remote_id }
    old["FullyQualifiedName"] = "Merged"
    refusals = [ refusal("2500") ]
    @company.before_create = ->(entity) { raise refusals.shift if entity == "Purchase" && refusals.any? }
    create_settled_transaction(name: "Second")

    deliver
    deliver
    assert_equal 2, @item.postings.sent.count
    assert_not_equal old["Id"], category.reload.remote_id
  end

  test "an account switched off while a transaction is prepared is not sent" do
    create_settled_transaction
    @company.define_singleton_method(:preferences) do
      QuickbooksItem.sole.update_settings({}, account_ids: [])
      {}
    end

    deliver
    assert_empty @company.money
    assert_empty @item.postings
  end

  test "a failed lookup never rejects a posting that may be stored" do
    create_settled_transaction
    @company.after_create = ->(entity) { raise no_answer unless entity == "Account" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }

    @company.stubs(:query_all).raises(refusal("4000"))
    travel(1.day) { assert_raises(Provider::QuickbooksOnline::Error) { deliver } }

    assert @item.postings.sole.sending?
  end

  test "a refusal is recorded and the rest carries on" do
    create_settled_transaction(name: "Bad", date: 6.days.ago.to_date)
    create_settled_transaction(name: "Good")
    refusals = [ refusal("2500") ]
    @company.before_create = ->(entity) { raise refusals.shift if entity == "Purchase" && refusals.any? }

    deliver

    assert_equal({ "Bad" => "rejected", "Good" => "sent" }, @item.postings.to_h { |posting| [ posting.memo, posting.status ] })
  end

  test "a duplicate number means it is already there" do
    create_settled_transaction
    @company.after_create = ->(entity) { raise refusal("6140") if entity == "Purchase" }

    deliver

    assert @item.postings.sole.sent?
  end

  test "waits when Intuit asks to slow down" do
    create_settled_transaction
    limited = Provider::QuickbooksOnline::Error.new("Slow down", :rate_limited, status: 429)
    @company.before_create = ->(entity) { raise limited if entity == "Purchase" }

    freeze_time do
      assert_raises(Provider::QuickbooksOnline::Error) { deliver }
      assert_equal 1.minute.from_now, @item.postings.sole.next_attempt_at
    end
  end

  test "does not send into closed books" do
    create_settled_transaction(date: 5.days.ago.to_date)
    @company.preferences = { "AccountingInfoPrefs" => { "BookCloseDate" => 5.days.ago.to_date.iso8601 } }

    deliver

    assert_empty @company.money
    assert_equal "closed", @item.postings.sole.error_code
  end

  test "names the currency only for a company with several" do
    create_settled_transaction
    @company.preferences = { "CurrencyPrefs" => { "MultiCurrencyEnabled" => true } }

    deliver

    assert_equal({ "value" => "USD" }, @company.money.sole["CurrencyRef"])
  end

  test "uses accounts the company already has, whatever their case" do
    @company.add("Account", "Name" => "checking account", "AccountType" => "Bank")
    draw = @company.add("Account", "Name" => "Owner's draw", "AccountType" => "Equity")
    @item.chart.for_category(categories(:food_and_drink)).update!(remote_name: "Owner's Draw")
    create_settled_transaction

    deliver

    assert_equal 2, @company.records["Account"].size
    assert_equal draw["Id"], @company.money.sole.dig("Line", 0, "AccountBasedExpenseLineDetail", "AccountRef", "value")
  end

  test "creates a missing sub-account under its parent" do
    @item.chart.for_category(categories(:food_and_drink)).update!(remote_name: "Meals:Team lunches")
    create_settled_transaction

    deliver

    parent, child = @company.records["Account"].select { |account| account["FullyQualifiedName"].start_with?("Meals") }
    assert_equal [ parent["Id"], "Expense" ], [ child.dig("ParentRef", "value"), child["AccountType"] ]
  end

  test "holds what posts to an inactive account or one of the wrong type until it is put right" do
    @company.add("Account", "Name" => "Checking Account", "AccountType" => "Expense")
    create_settled_transaction(date: 6.days.ago.to_date)
    deliver
    assert_match(/type Expense/, checking_problem)

    @company.records["Account"].first.merge!("AccountType" => "Bank", "Active" => false)
    check_again
    assert_match(/inactive/, checking_problem)
    assert_empty @company.money
    assert_empty @item.postings

    @company.records["Account"].first.merge!("Active" => true)
    check_again
    assert_nil checking_problem
    assert_equal 1, @company.money.size
  end

  test "an account that cannot be created does not hold up the rest" do
    @company.add("Account", "Name" => "Food & Drink", "AccountType" => "Expense")
    @company.add("Account", "Name" => "Checking Account", "AccountType" => "Bank")
    create_settled_transaction(account: accounts(:credit_card), date: 9.days.ago.to_date)
    create_settled_transaction
    @company.before_create = ->(entity) { raise no_answer if entity == "Account" }

    deliver

    assert_equal 1, @company.money.size
    assert_equal 1, QuickbooksItem.find(@item.id).planner.waiting[:account_problem]
  end

  test "an account on hold does not keep a long queue waiting" do
    @company.add("Account", "Name" => "Credit Card", "AccountType" => "Expense")
    3.times { create_settled_transaction(account: accounts(:credit_card), date: 8.days.ago.to_date) }
    create_settled_transaction
    stub_const(QuickbooksItem::OnlineCourier, :POSTINGS_PER_SYNC, 2) { 2.times { deliver } }

    assert_equal 1, @company.money.size
    assert_equal 1, @item.logs.where(event: "account_problem").count
  end

  test "accounts that cannot be created hold up the rest for one run at most" do
    create_settled_transaction(account: accounts(:credit_card), date: 9.days.ago.to_date)
    create_settled_transaction(date: 8.days.ago.to_date)
    @item.chart.for_account(accounts(:connected)).update!(enabled: true)
    create_settled_transaction(account: accounts(:connected))
    @company.add("Account", "Name" => "Food & Drink", "AccountType" => "Expense")
    @company.add("Account", "Name" => "Plaid Depository Account", "AccountType" => "Bank")
    @company.before_create = ->(entity) { raise no_answer if entity == "Account" }

    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    deliver

    assert_equal 1, @company.money.size
  end

  test "a request that never arrived waits once its account is switched off" do
    create_settled_transaction
    @company.before_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.before_create = nil
    @item.reload.update_settings({}, account_ids: [])

    travel(1.day) { deliver }
    travel(3.days) { deliver }

    assert_empty @company.money
    assert_equal [ @item.postings.sole ], @item.postings.needs_attention
    assert_equal 1, @item.logs.where(event: "needs_attention").count
  end

  test "switching an account off never rejects what QuickBooks may hold" do
    create_settled_transaction(amount: -10)
    @company.after_create = ->(entity) { raise no_answer if entity == "Deposit" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @company.after_create = nil
    @company.records["Deposit"].sole["PrivateNote"] = "Tidied by the bookkeeper"
    @item.reload.update_settings({}, account_ids: [])
    travel(1.day) { deliver }
    assert_not @item.postings.sole.rejected?

    @item.reload.update_settings({}, account_ids: [ accounts(:depository).id ])
    @item.outbox.retry!(@item.postings.sole)
    travel(2.days) { deliver }

    assert @item.postings.sole.sent?
    assert_equal 1, @company.money.size
  end

  test "an account that stays behind when a member moves is not sent again" do
    joint = accounts(:depository)
    joint.update!(owner: users(:family_member))
    joint.account_shares.where(user: @item.user).delete_all
    joint.account_shares.create!(user: @item.user, permission: "full_control")
    create_settled_transaction
    deliver
    @item.user.transfer_to_family!(Family.create!(name: "New", currency: "USD"), role: "admin")

    @item = create_quickbooks_item(user: users(:family_member), accounts: [ joint ])
    deliver

    assert_equal 1, @company.money.size
  end

  test "stops when a second account cannot be created either" do
    create_settled_transaction(account: accounts(:credit_card), date: 9.days.ago.to_date)
    create_settled_transaction
    @company.before_create = ->(entity) { raise no_answer if entity == "Account" }

    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
  end

  test "retrying an unanswered posting neither rejects nor repeats what is stored" do
    create_settled_transaction(amount: 10)
    @company.after_create = ->(entity) { raise no_answer if entity == "Purchase" }
    assert_raises(Provider::QuickbooksOnline::Error) { deliver }
    @item.postings.sole.update!(attempts: QuickbooksItem::Outbox::MAX_ATTEMPTS)
    @company.after_create = nil
    @company.forget_request_ids
    @company.preferences = { "AccountingInfoPrefs" => { "BookCloseDate" => Date.current.iso8601 } }

    @item.outbox.retry!(@item.postings.sole)
    travel(3.days) { deliver }

    assert @item.postings.sole.sent?
    assert_equal 1, @company.money.size
  end

  test "a failure before sending leaves nothing claimed" do
    create_settled_transaction
    @company.stubs(:preferences).raises(no_answer)

    assert_raises(Provider::QuickbooksOnline::Error) { deliver }

    assert_empty @item.postings
  end

  test "stops as soon as the member switches sending off" do
    create_settled_transaction(date: 6.days.ago.to_date)
    create_settled_transaction
    @company.after_create = ->(entity) { @item.class.where(id: @item.id).update_all(sending_enabled: false) if entity == "Purchase" }

    deliver

    assert_equal 1, @company.money.size
  end

  private
    def deliver
      item = QuickbooksItem.find(@item.id)
      QuickbooksItem::OnlineCourier.new(item).deliver
    end

    def account_id(name)
      @company.records["Account"].find { |account| account["FullyQualifiedName"] == name }.fetch("Id")
    end

    def check_again
      @item.recheck_accounts!(now: true)
      deliver
    end

    def checking_problem
      @item.mappings.find_by!(key: QuickbooksMapping.key_for(accounts(:depository))).problem
    end

    def no_answer
      Provider::QuickbooksOnline::Error.new("No answer", :no_answer)
    end

    def refusal(code)
      Provider::QuickbooksOnline::Error.new("Refused", :validation, status: 400, code: code)
    end
end
