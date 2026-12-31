require "test_helper"

class BalanceSheet::NetWorthSeriesBuilderTest < ActiveSupport::TestCase
  include BalanceTestHelper

  setup do
    @family = families(:dylan_family)
    @asset_account = accounts(:depository)
    @liability_account = accounts(:credit_card)
  end

  test "net worth series cache key changes when the family currency changes" do
    period = Period.last_30_days
    before = builder.send(:cache_key, period)
    @family.update!(currency: "EUR")
    after = BalanceSheet::NetWorthSeriesBuilder.new(@family.reload).send(:cache_key, period)

    assert_not_equal before, after
  end

  # An account with no rate is left out of the series. A rate stored later,
  # by the market data import or a provider lookup on the balance sheet,
  # must reach the chart as it reaches the totals beside it.
  test "cache key changes when an exchange rate is stored" do
    period = Period.last_30_days
    before = BalanceSheet::NetWorthSeriesBuilder.new(@family).send(:cache_key, period)
    travel 1.second do
      ExchangeRate.create!(from_currency: "KRW", to_currency: @family.currency, date: Date.current, rate: 0.00075)
    end
    after = BalanceSheet::NetWorthSeriesBuilder.new(@family.reload).send(:cache_key, period)

    assert_not_equal before, after
  end

  test "net worth series cache key changes through the account deletion lifecycle and does not revert" do
    period = Period.last_30_days

    # Ensure @liability_account has the newest updated_at timestamp so deleting
    # @asset_account causes accounts.maximum(:updated_at) to revert to the same timestamp.
    @liability_account.touch
    k0 = builder.send(:cache_key, period)

    # Mark older account for deletion (K1)
    @asset_account.mark_for_deletion!
    k1 = BalanceSheet::NetWorthSeriesBuilder.new(@family.reload).send(:cache_key, period)

    # Destroy the account completely (K2, simulating DestroyJob)
    @asset_account.destroy!
    k2 = BalanceSheet::NetWorthSeriesBuilder.new(@family.reload).send(:cache_key, period)

    assert_not_equal k0, k1
    assert_not_equal k1, k2
    # Regression assertion for #4200: ensure key does not revert to pre-deletion state (k0)
    assert_not_equal k0, k2
  end

  # Removing a share writes neither the account nor any newer share, so the
  # cached series has to notice that the set of accounts changed.
  test "a removed share leaves the cached series when a newer share remains" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    member = users(:family_member)
    period = Period.last_30_days
    @family.accounts.each { |account| account.balances.destroy_all }
    create_balance(account: @asset_account, date: Date.current, balance: 5000)
    create_balance(account: @liability_account, date: Date.current, balance: 1000)
    older_share = account_shares(:depository_shared_with_member)
    older_share.update_columns(updated_at: 1.day.ago)

    before = BalanceSheet::NetWorthSeriesBuilder.new(@family, user: member).net_worth_series(period: period)
    older_share.destroy!
    after = BalanceSheet::NetWorthSeriesBuilder.new(@family, user: member).net_worth_series(period: period)

    assert_equal 4000, before.values.last.value.amount
    assert_equal(-1000, after.values.last.value.amount)
  end

  test "an account a member stops counting, or stops owning, leaves the cached series" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    member = users(:family_member)
    period = Period.last_30_days
    @family.accounts.each { |account| account.balances.destroy_all }
    create_balance(account: @asset_account, date: Date.current, balance: 5000)
    create_balance(account: @liability_account, date: Date.current, balance: 1000)
    share = account_shares(:depository_shared_with_member)
    AccountShare.where(user: member).update_all(updated_at: 1.day.from_now)
    total = -> { BalanceSheet::NetWorthSeriesBuilder.new(@family, user: member).net_worth_series(period: period).values.last.value.amount }

    assert_equal 4000, total.()
    share.update_columns(include_in_finances: false)
    assert_equal(-1000, total.())

    share.destroy!
    @asset_account.update_columns(owner_id: member.id)
    assert_equal 4000, total.()
    @asset_account.update_columns(owner_id: users(:family_admin).id)
    assert_equal(-1000, total.())
  end

  # The accounts are read before the family's version, so the key has to carry
  # what was read from them.
  test "a member's cache key follows the day a closed account stops counting" do
    member = users(:family_member)
    period = Period.last_30_days
    key = -> { BalanceSheet::NetWorthSeriesBuilder.new(@family, user: member).send(:cache_key, period) }

    open_key = key.()
    @asset_account.update_columns(status: "disabled", disabled_at: Time.current)
    closed_key = key.()
    @asset_account.update_columns(disabled_at: 3.days.ago)

    assert_not_equal open_key, closed_key
    assert_not_equal closed_key, key.()
  end

  # A full and a narrowed series may share an entry only when they are built
  # from the same accounts, so that the entry is right for both.
  test "full and narrowed series share a cache key only when they chart the same accounts" do
    member = users(:family_member)
    period = Period.last_30_days
    @family.accounts.each { |account| account.balances.destroy_all }
    create_balance(account: @asset_account, date: Date.current, balance: 5000)
    create_balance(account: @liability_account, date: Date.current, balance: 1000)

    build = ->(user: nil, accounts: nil) { BalanceSheet::NetWorthSeriesBuilder.new(@family, user: user, accounts: accounts) }
    key = ->(builder) { builder.send(:cache_key, period) }
    data = ->(builder) { builder.net_worth_series(period: period).values.map { |v| [ v.date, v.value.amount ] } }

    full = build.(user: member)
    same = build.(user: member, accounts: Account.where(id: [ @asset_account.id, @liability_account.id ]))
    narrower = build.(user: member, accounts: Account.where(id: @asset_account.id))

    assert_equal key.(full), key.(same)
    assert_equal data.(full), data.(same)
    assert_not_equal key.(full), key.(narrower)
    assert_not_equal data.(full), data.(narrower)

    family_wide = build.()
    everything = build.(accounts: @family.accounts)
    subset = build.(accounts: Account.where(id: @asset_account.id))

    assert_not_equal key.(family_wide), key.(everything)
    assert_not_equal key.(family_wide), key.(subset)
    assert_not_equal key.(everything), key.(subset)
  end

  private
    def builder
      BalanceSheet::NetWorthSeriesBuilder.new(@family)
    end
end
