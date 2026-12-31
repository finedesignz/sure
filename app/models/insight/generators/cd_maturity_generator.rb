# Flags a certificate of deposit that matures within ALERT_DAYS, and one that
# has matured with no decision to renew or withdraw it. A CD's bank often rolls
# it into a new term on its own, so the date is worth knowing ahead of time.
class Insight::Generators::CdMaturityGenerator < Insight::Generator
  produces "cd_maturity"

  ALERT_DAYS = 14

  def generate
    shared_cd_accounts.filter_map { |account| maturity_insight(account) }
  end

  private
    # The insight names the account to the whole family, so only CDs every
    # active member can see qualify, as for IdleCashGenerator.
    def shared_cd_accounts
      family.accounts.visible.accessible_by_all_active_members
        .certificates_of_deposit
        .includes(:accountable)
        .order(:created_at, :id)
    end

    def maturity_insight(account)
      cd = account.accountable
      days = cd.days_to_maturity
      return unless days && days <= ALERT_DAYS
      return if cd.matured? && !cd.maturity_undecided?

      stage = cd.matured? ? "matured" : "upcoming"

      build_insight(
        insight_type: "cd_maturity",
        priority: cd.matured? ? "high" : "medium",
        title: I18n.t("insights.titles.cd_maturity.#{stage}", account: account.name),
        template_key: cd.matured? ? "cd_maturity.matured" : "cd_maturity.upcoming_#{cd.maturity_decision}",
        facts: {
          account: account.name,
          balance: account.balance_money.format,
          matures_on: I18n.l(cd.maturity_date, format: :long),
          days_left: I18n.t("insights.figures.cd_days_left", count: days)
        },
        # The countdown and balance are display facts. Only reaching maturity
        # (or a new date, through the dedup key) brings the card back.
        metadata: {
          account_id: account.id,
          maturity_date: cd.maturity_date.iso8601,
          stage: stage
        },
        dedup_key: "cd_maturity:#{account.id}:#{cd.maturity_date.iso8601}"
      )
    end
end
