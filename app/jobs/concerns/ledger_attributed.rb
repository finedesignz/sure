# For jobs that write entries because a user asked for it. The user who started
# the work is carried along and named in the change history. It only feeds
# LedgerChange: Current.user and the job's permissions are unchanged.
module LedgerAttributed
  extend ActiveSupport::Concern

  # For work a signed-in person's request starts without them asking for it
  # (the sync on the first page of the day). Jobs built in the block carry no user.
  def self.unattended(&block)
    Current.set(ledger_unattended: true, &block)
  end

  included do
    attr_accessor :ledger_actor_id, :ledger_impersonator_id

    around_perform do |job, block|
      Current.set(ledger_actor: User.find_by(id: job.ledger_actor_id),
                  ledger_impersonator: User.find_by(id: job.ledger_impersonator_id)) { block.call }
    end
  end

  # Read when the job is built, so a job saved to run later (Ai::GenerationRun)
  # already knows who started it.
  def initialize(*arguments)
    super
    return if Current.ledger_unattended

    self.ledger_actor_id = (Current.user || Current.ledger_actor)&.id
    impersonator = (Current.true_user if Current.true_user != Current.user) || Current.ledger_impersonator
    self.ledger_impersonator_id = impersonator&.id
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
