# The drawer's reimbursement and question forms. Each acts on one transaction and
# needs the access notes and tags need.
module TransactionFollowupDrawer
  extend ActiveSupport::Concern

  included do
    include StreamExtensions, ActionView::RecordIdentifier, TransactionFollowupLists

    before_action :require_preview_features!
    before_action :set_entry
    before_action :require_annotate_permission!

    helper_method :can_annotate_entry?
  end

  private
    def set_entry
      @entry = Current.accessible_entries.where(entryable_type: "Transaction").find(params[:transaction_id])
    end

    def require_annotate_permission!
      require_account_permission!(@entry.account, :annotate, redirect_path: transaction_path(@entry))
    end

    def can_annotate_entry?
      true
    end

    # A followup is the user's own work on the transaction, so a sync must not
    # prune or overwrite it, as with notes and tags.
    def keep_from_sync!
      @entry.mark_user_modified!
    end

    def respond_with_section(section, alert: nil, replace: true)
      @entry.transaction.reload

      respond_to do |format|
        format.html { redirect_back_or_to transaction_path(@entry), alert: alert }
        format.turbo_stream do
          flash.now[:alert] = alert if alert

          render turbo_stream: [
            (turbo_stream.replace(
              dom_id(@entry, section),
              partial: "transactions/#{section}",
              locals: { entry: @entry, can_annotate: true }
            ) if replace),
            turbo_stream.replace(
              dom_id(@entry, :protection),
              partial: "entries/protection_indicator",
              locals: { entry: @entry, unlock_path: unlock_transaction_path(@entry.transaction) }
            ),
            list_stream(section),
            *flash_notification_stream_items
          ].compact
        end
      end
    end

    # Redraws the follow-up list under the drawer, when it was opened from one.
    def list_stream(section)
      path, target, template = case section
      when :reimbursement
        [ transactions_reimbursements_path, "reimbursements_list", "transactions/reimbursements/index" ]
      when :questions
        [ transactions_questions_path, "open_questions_list", "transactions/questions/index" ]
      end
      return unless request.referer && URI.parse(request.referer).path == path

      section == :reimbursement ? load_reimbursements_list : load_questions_list
      turbo_stream.replace(target, template: template)
    rescue URI::InvalidURIError
      nil
    end
end
