require "test_helper"

class ContributionsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in @admin = users(:family_admin)
    @member = users(:family_member)
    [ @admin, @member ].each { _1.update!(preferences: (_1.preferences || {}).merge("preview_features_enabled" => true)) }
    @account = @admin.family.accounts.create!(name: "My IRA", balance: 0, currency: "USD", owner: @admin, accountable: Investment.new(subtype: "ira"))
    @entry = create_transaction(account: @account, amount: -900, date: Date.new(2026, 2, 1), name: "IRA deposit")
  end

  test "falls back to the default year for non-scalar year parameters" do
    travel_to Date.new(2026, 6, 1) do
      [ [ "2025" ], { value: "2025" } ].each do |value|
        get contributions_url, params: { year: value }
        assert_response :success
        assert_select "li", text: /IRA deposit/
      end
    end
  end

  test "the over-limit amount is privacy sensitive" do
    @entry.update!(amount: -8000)
    @entry.entryable.designate_contribution!(counted: true, tax_year: 2026, source: "employee")

    get contributions_url(year: 2026)

    assert_select ".privacy-sensitive", text: /Over by \$500\.00/
  end

  test "contribution profile fields are filtered from logs" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter("profile" => { "birth_year" => "1970", "hsa_coverage" => "family" })

    assert_equal "[FILTERED]", filtered.dig("profile", "birth_year")
    assert_equal "[FILTERED]", filtered.dig("profile", "hsa_coverage")
  end

  test "shows the room left and lets the deposit be counted for last year" do
    get contributions_url(year: 2026)

    assert_response :success
    assert_select "li", text: /IRA deposit/

    patch contribution_entry_url(@entry, year: 2025), params: { contribution: { counted: "1", tax_year: "2025", source: "employee" } }

    assert_redirected_to contributions_url(year: 2025)
    assert_equal({ "counted" => true, "tax_year" => 2025, "source" => "employee" }, @entry.entryable.reload.contribution)

    get contributions_url(year: 2025)

    assert_select "p", text: /\$6,100\.00 left/
  end

  test "rejects a nonnumeric scalar tax year without changing the designation" do
    patch contribution_entry_url(@entry, year: 2026),
          params: { contribution: { counted: true, tax_year: true, source: "employee" } }, as: :json

    assert_redirected_to contributions_url(year: 2026)
    assert_equal I18n.t("contributions.update.invalid"), flash[:alert]
    assert_empty @entry.entryable.reload.contribution
  end

  test "refuses a tax year the entry cannot count for" do
    patch contribution_entry_url(@entry, year: 2026), params: { contribution: { counted: "1", tax_year: "2024", source: "employee" } }

    assert_equal I18n.t("contributions.update.invalid"), flash[:alert]
    assert_empty @entry.entryable.reload.contribution
  end

  test "a member without access cannot change an entry" do
    sign_in @member

    patch contribution_entry_url(@entry, year: 2026), params: { contribution: { counted: "0", tax_year: "2026", source: "employee" } }

    assert_response :not_found
    assert_empty @entry.entryable.reload.contribution
  end

  test "a read-only share cannot change an entry" do
    @account.share_with!(@member, permission: "read_only")
    sign_in @member

    patch contribution_entry_url(@entry, year: 2026), params: { contribution: { counted: "0", tax_year: "2026", source: "employee" } }

    assert_equal I18n.t("accounts.not_authorized"), flash[:alert]
    assert_empty @entry.entryable.reload.contribution
  end

  test "saves a birth year, and only for oneself unless admin" do
    patch contribution_profile_url(@admin, year: 2026), params: { profile: { birth_year: "1970", hsa_coverage: "family" } }

    assert_equal({ birth_year: 1970, hsa_coverage: "family" }, @admin.reload.contribution_profile(2026))

    sign_in @member
    patch contribution_profile_url(@admin), params: { profile: { birth_year: "1980", hsa_coverage: "self_only" } }

    assert_equal 1970, @admin.reload.contribution_profile(2026)[:birth_year]
  end

  test "cannot reach a person in another family" do
    patch contribution_profile_url(users(:empty)), params: { profile: { birth_year: "1970", hsa_coverage: "family" } }

    assert_response :not_found
  end
end
