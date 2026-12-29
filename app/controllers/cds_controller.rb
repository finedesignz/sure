# The register of certificates of deposit: every CD the user can open, with
# its term. Changing a term takes write access to the account.
class CdsController < ApplicationController
  before_action :require_preview_features!
  before_action :set_account, only: %i[edit update]

  def index
    @accounts = cd_accounts.includes(:accountable).to_a.sort_by do |account|
      # Soonest maturity first; CDs still missing a date go last.
      date = account.accountable.maturity_date
      [ date ? 0 : 1, date || Date.current, account.name ]
    end
    @writable_account_ids = Current.family.accounts.writable_by(Current.user).where(id: @accounts.map(&:id)).pluck(:id).to_set
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.accounts"), accounts_path ],
      [ t(".title"), nil ]
    ]

    render layout: "settings"
  end

  def edit
  end

  def update
    if @account.accountable.update(term_params)
      frame_redirect_to cds_path, notice: t(".success")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private
    def cd_accounts
      Current.user.accessible_accounts.visible.certificates_of_deposit
    end

    def set_account
      @account = cd_accounts.find(params[:id])
      require_account_permission!(@account, redirect_path: cds_path)
    end

    def term_params
      params.require(:depository).permit(:maturity_date, :apy, :maturity_decision)
    end
end
