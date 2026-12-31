require "test_helper"

class Insight::Generators::CdMaturityGeneratorTest < ActiveSupport::TestCase
  setup do
    travel_to Date.new(2026, 3, 1)
    @family = families(:dylan_family)
    # Owned by the admin and shared with the member by fixture.
    @account = accounts(:depository)
    @account.accountable.update!(subtype: "cd", maturity_date: Date.new(2026, 3, 15), apy: 5)
  end

  test "flags a CD that matures within 14 days" do
    insight = generate.sole

    assert_equal "cd_maturity", insight.insight_type
    assert_equal "medium", insight.priority
    assert_equal "cd_maturity.upcoming_undecided", insight.template_key
    assert_equal "cd_maturity:#{@account.id}:2026-03-15", insight.dedup_key
    assert_equal({ account_id: @account.id, maturity_date: "2026-03-15", stage: "upcoming" }, insight.metadata)
  end

  test "ignores a CD further out, one without a date and a non-CD" do
    @account.accountable.update!(maturity_date: Date.new(2026, 3, 16))
    assert_empty generate

    @account.accountable.update!(maturity_date: nil)
    assert_empty generate

    @account.accountable.update!(subtype: "savings", maturity_date: Date.new(2026, 3, 2))
    assert_empty generate
  end

  test "flags a matured CD until a decision is recorded" do
    travel_to Date.new(2026, 3, 15)

    insight = generate.sole
    assert_equal "high", insight.priority
    assert_equal "cd_maturity.matured", insight.template_key
    assert_equal "matured", insight.metadata[:stage]

    @account.accountable.update!(maturity_decision: "withdraw")
    assert_empty generate
  end

  test "a dismissed upcoming alert comes back when the CD matures" do
    admin = users(:family_admin)
    admin.update!(preferences: admin.preferences.to_h.merge("preview_features_enabled" => true))
    GenerateInsightsJob.perform_now(family_id: @family.id)
    insight = @family.insights.where(insight_type: "cd_maturity").sole
    insight.update!(status: "dismissed", dismissed_at: Time.current)

    travel_to Date.new(2026, 3, 16) do
      GenerateInsightsJob.perform_now(family_id: @family.id)
    end

    assert_equal %w[active high], [ insight.reload.status, insight.priority ]
    assert_match @account.name, insight.title
  end

  test "names no CD that an active member cannot open" do
    @account.account_shares.destroy_all

    assert_empty generate
  end

  test "names no CD of another family" do
    assert_empty Insight::Generators::CdMaturityGenerator.new(families(:empty)).generate
  end

  test "every template is filled in each translated locale" do
    %i[en es].each do |locale|
      I18n.with_locale(locale) do
        Depository::MATURITY_DECISIONS.each do |decision|
          @account.accountable.update!(maturity_date: Date.new(2026, 3, 15), maturity_decision: decision)
          assert_includes Insight::BodyWriter.new.write(generate.sole), @account.name
        end

        @account.accountable.update!(maturity_date: Date.new(2026, 2, 1), maturity_decision: "undecided")
        assert_includes Insight::BodyWriter.new.write(generate.sole), @account.name
      end
    end
  end

  private
    def generate
      Insight::Generators::CdMaturityGenerator.new(@family).generate
    end
end
