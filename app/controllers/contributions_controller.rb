# Contributions against the yearly limits, for the accounts the user can see.
class ContributionsController < ApplicationController
  before_action :require_preview_features!

  def show
    @year = selected_year
    @summaries = Contribution::Tracker.new(user: Current.user, year: @year).summaries
    owners = @summaries.filter_map(&:owner).uniq
    @editable_owners = owners.select { editable_profile?(_1) }
    @annotatable_account_ids = @summaries.flat_map { |summary| summary.rows.map { _1.entry.account } }
                                         .uniq
                                         .select { AccountPolicy.new(Current.user, _1).annotate? }
                                         .map(&:id).to_set
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.accounts"), accounts_path ],
      [ t(".title"), nil ]
    ]

    render layout: "settings"
  end

  # One entry's designation.
  def update
    entry = Contribution::Tracker.new(user: Current.user, year: selected_year).candidate(params[:id])
    return unless require_account_permission!(entry.account, :annotate, redirect_path: contributions_path)

    designation = params.expect(contribution: [ :counted, :tax_year, :source ])
    tax_year = Integer(designation[:tax_year].to_s, 10, exception: false)

    if Contribution::Tracker.tax_years_for(entry).include?(tax_year) && Transaction::ContributionDesignation::SOURCES.include?(designation[:source])
      entry.entryable.designate_contribution!(
        counted: ActiveModel::Type::Boolean.new.cast(designation[:counted]) == true,
        tax_year: tax_year,
        source: designation[:source]
      )
      redirect_to contributions_path(year: selected_year), notice: t(".updated")
    else
      redirect_to contributions_path(year: selected_year), alert: t(".invalid")
    end
  end

  # A person's birth year and HSA coverage.
  def profile
    person = Current.family.users.find(params[:user_id])
    return redirect_to contributions_path, alert: t("accounts.not_authorized") unless editable_profile?(person)

    profile = params.expect(profile: [ :birth_year, :hsa_coverage ])

    if person.update_contribution_profile(birth_year: profile[:birth_year], hsa_coverage: profile[:hsa_coverage], tax_year: selected_year)
      redirect_to contributions_path(year: selected_year), notice: t(".updated")
    else
      redirect_to contributions_path(year: selected_year), alert: t(".invalid")
    end
  end

  private
    def editable_profile?(person)
      person == Current.user || Current.user.admin?
    end

    def selected_year
      years = Contribution::Limits.years
      value = params[:year]
      year = Integer(value.to_s, 10, exception: false) if value.is_a?(String) || value.is_a?(Integer)
      return year if years.include?(year)

      years.include?(Date.current.year) ? Date.current.year : years.last
    end
end
