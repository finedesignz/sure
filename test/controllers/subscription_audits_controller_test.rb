require "test_helper"

class SubscriptionAuditsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    @family = @user.family
    @family.recurring_transactions.destroy_all
    ensure_tailwind_build
  end

  test "redirects users without preview access" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => false))

    get subscription_audit_url

    assert_redirected_to root_path
  end

  test "redirects when the family has switched recurring off" do
    @family.update!(recurring_transactions_disabled: true)

    get subscription_audit_url

    assert_redirected_to root_path
  end

  test "shows the empty state when nothing stands out" do
    create_subscription(name: "STREAMFLIX", amount: 15)

    get subscription_audit_url

    assert_response :success
    assert_select "main h1", text: I18n.t("subscription_audits.show.title")
    assert_select "p", text: I18n.t("subscription_audits.show.empty.title")
  end

  test "lists a flagged subscription with its reason and the savings" do
    create_subscription(name: "APP PRO", amount: 8, trial_ends_on: Date.current - 10)

    get subscription_audit_url

    assert_response :success
    assert_select "p", text: "APP PRO"
    assert_select "span,div", text: I18n.t("subscription_audits.show.signals.trial_converted.label")
    assert_match "$96.00", response.body
  end

  test "says so when a silent subscription has no recorded charge" do
    series = create_subscription(name: "NEVER BILLED", amount: 8, occurrence_count: 0)
    series.update_columns(created_at: 12.months.ago, last_occurrence_date: 9.months.ago.to_date)

    get subscription_audit_url

    assert_response :success
    assert_select "p", text: I18n.t("subscription_audits.show.signals.no_recent_payment.detail_never")
  end

  test "never shows another family's subscriptions" do
    other_account = families(:empty).accounts.create!(
      name: "Theirs", balance: 0, currency: "USD", accountable: Depository.new
    )
    families(:empty).recurring_transactions.create!(
      name: "THEIR SECRET SUB", account: other_account, amount: 9, currency: "USD", expected_day_of_month: 3,
      last_occurrence_date: Date.current - 3, next_expected_date: Date.current + 20, status: "active",
      bill_type: "subscription", manual: true, trial_ends_on: Date.current - 2
    )

    get subscription_audit_url

    assert_response :success
    assert_no_match "THEIR SECRET SUB", response.body
  end

  test "a member sees only subscriptions on accounts shared with them" do
    account = accounts(:depository)
    account.update!(owner: @user)
    account.account_shares.where(user: users(:family_member)).destroy_all
    create_subscription(name: "HIDDEN SUB", amount: 9, trial_ends_on: Date.current - 20)
    sign_in users(:family_member)
    users(:family_member).update!(preferences: { "preview_features_enabled" => true })

    get subscription_audit_url

    assert_response :success
    assert_no_match "HIDDEN SUB", response.body
  end

  test "the subscriptions list links to the audit" do
    create_subscription(name: "STREAMFLIX", amount: 15)

    get bills_url(view: "all", q: { bill_type: "subscription" })

    assert_response :success
    assert_select "a[href=?]", subscription_audit_path
  end

  private
    def create_subscription(name:, amount:, **attrs)
      due = Date.current + 15
      @family.recurring_transactions.create!(
        name: name, account: accounts(:depository), amount: amount, currency: "USD", expected_day_of_month: 12,
        anchor_date: due, last_occurrence_date: Date.current - 5, next_expected_date: due,
        status: "active", bill_type: "subscription", manual: true, occurrence_count: 3, **attrs
      )
    end
end
