# Carries whoever asked for a piece of work into the jobs that do it, so the
# change history can name them. ApplicationJob includes it, so a job enqueued by
# a user's request, or by such a job, needs nothing of its own, and a job the
# scheduler enqueues has nobody. It only feeds LedgerChange: Current.user and
# the job's permissions are unchanged.
module LedgerAttributed
  extend ActiveSupport::Concern

  # For work a signed-in person's request starts without them asking for it
  # (the sync on the first page of the day). Jobs and syncs created in the
  # block carry no user.
  def self.unattended(&block)
    Current.set(ledger_unattended: true, &block)
  end

  # Who the work being done or started now is for, and who was impersonating
  # them. Work run on behalf of a stored requester ignores the signed-in user,
  # because one person's request can finish another's sync.
  def self.actors
    return [ nil, nil ] if Current.ledger_unattended
    return [ Current.ledger_actor, Current.ledger_impersonator ] if Current.ledger_delegated

    impersonator = (Current.true_user if Current.true_user != Current.user) || Current.ledger_impersonator
    [ Current.user || Current.ledger_actor, impersonator ]
  end

  def self.requester_ids
    actors.map { _1&.id }
  end

  # Runs work on behalf of the stored ids. Without them it is unattended, even
  # inside a request or a job that belongs to someone else.
  def self.on_behalf_of(actor_id, impersonator_id, &block)
    Current.set(ledger_actor: (User.find_by(id: actor_id) if actor_id),
                ledger_impersonator: (User.find_by(id: impersonator_id) if impersonator_id),
                ledger_delegated: true, ledger_unattended: nil, &block)
  end

  included do
    attr_accessor :ledger_actor_id, :ledger_impersonator_id

    around_perform do |job, block|
      LedgerAttributed.on_behalf_of(job.ledger_actor_id, job.ledger_impersonator_id) { block.call }
    end
  end

  # Read when the job is built, so a job saved to run later (Ai::GenerationRun)
  # already knows who started it.
  def initialize(*arguments)
    super
    self.ledger_actor_id, self.ledger_impersonator_id = LedgerAttributed.requester_ids
  end
  ruby2_keywords(:initialize)

  def serialize
    super.merge({ "ledger_actor_id" => ledger_actor_id, "ledger_impersonator_id" => ledger_impersonator_id }.compact)
  end

  def deserialize(job_data)
    super
    self.ledger_actor_id = job_data["ledger_actor_id"]
    self.ledger_impersonator_id = job_data["ledger_impersonator_id"]
  end
end
