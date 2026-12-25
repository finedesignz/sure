# Where a family's subscriptions get a second look: the ones that look
# forgotten, doubled up or quietly dearer, and what dropping them would save.
# Read-only; pausing or editing goes through the bill's own actions.
class SubscriptionAuditsController < ApplicationController
  include RecurringFeatureGuardable

  before_action :ensure_recurring_enabled

  def show
    @audit = RecurringTransaction::SubscriptionAudit.new(
      Current.family,
      series_scope: Current.family.recurring_transactions.accessible_by(Current.user)
    )
  end
end
