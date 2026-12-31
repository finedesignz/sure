require "test_helper"

class CdsControllerTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Date.new(2026, 3, 1)
    sign_in @admin = users(:family_admin)
    @member = users(:family_member)
    [ @admin, @member ].each { _1.update!(preferences: (_1.preferences || {}).merge("preview_features_enabled" => true)) }
    @account = accounts(:depository)
    @account.accountable.update!(subtype: "cd", maturity_date: Date.new(2027, 3, 1), apy: 5)
    @share = @account.account_shares.find_by!(user: @member)
  end

  test "stays behind the preview gate" do
    @admin.update!(preferences: @admin.preferences.merge("preview_features_enabled" => false))

    get cds_url
    assert_redirected_to root_url

    get contributions_url
    assert_redirected_to root_url
  end

  test "lists the CDs the user can open, and no other depository" do
    get cds_url

    assert_response :success
    assert_select "a[href=?]", account_path(@account)
    assert_select "a[href=?]", account_path(accounts(:connected)), count: 0
    assert_select "a[href=?]", edit_cd_path(@account)
    assert_select "td", text: "365 days"
  end

  test "links to the register from accounts only when there is a CD" do
    get accounts_url
    assert_select "a[href=?]", cds_path

    @account.accountable.update!(subtype: "savings")
    get accounts_url
    assert_select "a[href=?]", cds_path, count: 0
  end

  test "rejects malformed term parameters without changing the CD" do
    [ "invalid", [ "invalid" ] ].each do |value|
      patch cd_url(@account), params: { depository: value }
      assert_response :bad_request
      assert_equal Date.new(2027, 3, 1), @account.accountable.reload.maturity_date
    end
  end

  test "rejects an invalid date without clearing the saved date" do
    patch cd_url(@account), params: { depository: { maturity_date: "2027-02-30" } }

    assert_response :unprocessable_entity
    assert_equal Date.new(2027, 3, 1), @account.accountable.reload.maturity_date
  end

  test "records the term and decision" do
    patch cd_url(@account), params: { depository: { maturity_date: "2027-03-01", apy: "4.25", maturity_decision: "withdraw" } }

    assert_redirected_to cds_url
    cd = @account.accountable.reload
    assert_equal BigDecimal("4.25"), cd.apy
    assert_equal "withdraw", cd.maturity_decision
  end

  test "renders the edit dialog and shows a rejected rate in it" do
    get edit_cd_url(@account)
    assert_response :success
    assert_select "input[name=?]", "depository[maturity_date]"

    patch cd_url(@account), params: { depository: { apy: "101" } }
    assert_response :unprocessable_entity
    assert_equal BigDecimal("5"), @account.accountable.reload.apy
  end

  test "a member with full control may change the term" do
    sign_in @member

    patch cd_url(@account), params: { depository: { maturity_decision: "renew" } }

    assert_equal "renew", @account.accountable.reload.maturity_decision
  end

  test "a member without write access sees the CD but cannot change it" do
    sign_in @member

    %w[read_only read_write].each do |permission|
      @share.update!(permission: permission)

      get cds_url
      assert_select "a[href=?]", account_path(@account)
      assert_select "a[href=?]", edit_cd_path(@account), count: 0

      get edit_cd_url(@account)
      assert_redirected_to cds_url

      patch cd_url(@account), params: { depository: { maturity_decision: "withdraw" } }
      assert_redirected_to cds_url
      assert_equal "undecided", @account.accountable.reload.maturity_decision
    end
  end

  test "a member without access neither sees nor changes the CD" do
    @share.destroy!
    sign_in @member

    get cds_url
    assert_select "a[href=?]", account_path(@account), count: 0

    get edit_cd_url(@account)
    assert_response :not_found

    patch cd_url(@account), params: { depository: { maturity_decision: "withdraw" } }
    assert_response :not_found
    assert_equal "undecided", @account.accountable.reload.maturity_decision
  end

  test "another family neither sees nor changes the CD" do
    outsider = users(:empty)
    outsider.update!(preferences: (outsider.preferences || {}).merge("preview_features_enabled" => true))
    sign_in outsider

    get cds_url
    assert_response :success
    assert_select "a[href=?]", account_path(@account), count: 0

    patch cd_url(@account), params: { depository: { maturity_decision: "withdraw" } }
    assert_response :not_found
    assert_equal "undecided", @account.accountable.reload.maturity_decision
  end

  test "a depository that is not a CD has no term to edit" do
    get edit_cd_url(accounts(:connected))

    assert_response :not_found
  end
end
