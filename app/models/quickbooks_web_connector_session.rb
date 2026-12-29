# One run of the QuickBooks Web Connector, from sign-in to closing. It lives in
# the database because each call of a run may reach another web process.
class QuickbooksWebConnectorSession < ApplicationRecord
  # Between two calls. QuickBooks can take minutes over one request.
  LIFETIME = 30.minutes
  # What the Web Connector was asked last: about the company, its currency or its
  # accounts, to add an account, whether a posting is there already, to store one, or
  # nothing in particular.
  STEPS = %w[company currency accounts add_account lookup posting idle].freeze

  belongs_to :quickbooks_item
  belongs_to :posting, class_name: "QuickbooksPosting", optional: true

  validates :step, inclusion: { in: STEPS }, allow_nil: true

  class << self
    # @return [String] the ticket that names the session, which is not stored
    # @raise [ActiveRecord::RecordNotUnique] when another run has just started
    def start!(item, postings_total:)
      ticket = SecureRandom.uuid
      transaction(requires_new: true) do
        create!(quickbooks_item: item, ticket_digest: digest(ticket), expires_at: LIFETIME.from_now, postings_total: postings_total)
      end
      ticket
    end

    def find_by_ticket(ticket)
      find_by(ticket_digest: digest(ticket), expires_at: Time.current..)
    end

    private
      def digest(ticket)
        Digest::SHA256.hexdigest(ticket.to_s)
      end
  end

  # Ends the run. A posting still without an answer may be in QuickBooks, so it is
  # left to be repeated. One that never left goes back to the planner.
  def finish!
    with_lock do
      if step.in?(%w[lookup posting]) && posting&.sending?
        quickbooks_item.outbox.postpone!(posting, code: "no_answer", message: I18n.t("quickbooks_desktop.problems.no_answer"))
      end
      quickbooks_item.outbox.release_unsent!
      destroy!
    end
  rescue ActiveRecord::RecordNotFound
    # Another call ended it first.
  end
end
