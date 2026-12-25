# One Sure entry as it was sent to QuickBooks, and the guard against sending it
# twice: the row, with its request id and exact payload, is saved before the
# request goes out.
#
#   * sending: sent without a known outcome. Resent as is, with the same
#     request id, until QuickBooks answers.
#   * posted: QuickBooks has it. Never sent again, whatever changes in Sure;
#     `changed_at` says it no longer matches, until the user marks it corrected.
#   * failed: QuickBooks refused it and created nothing. Built anew next time.
class QuickbooksPosting < ApplicationRecord
  belongs_to :quickbooks_connection

  enum :status, { sending: "sending", posted: "posted", failed: "failed" }

  scope :changed_since, -> { posted.where.not(changed_at: nil) }

  # Notes what Sure makes of the entry now: a digest, or GONE when there is
  # nothing of its own left to send.
  GONE = "gone".freeze

  def compare!(state)
    changed = state != digest && state != corrected_digest
    return if changed == changed_at.present? && state == current_digest

    update!(current_digest: state, changed_at: changed ? changed_at || Time.current : nil)
  end

  def gone?
    current_digest == GONE
  end

  # The user put QuickBooks right. Another change later is reported again.
  def corrected!
    update!(corrected_digest: current_digest, changed_at: nil)
  end

  # Whether a line is the same transaction, also when booked from its other leg.
  def same_as?(line)
    kind == line.kind.to_s && legs.to_h { |leg| leg.values_at("entry_id", "cents") } == line.legs.to_h { |leg| leg.values_at("entry_id", "cents") }
  end

  def money
    Money.new(amount, quickbooks_connection.family.currency)
  end
end
