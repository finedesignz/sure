# For jobs that write entries because a user asked for it. The user who enqueued
# the job is carried along and named in the change history. It only feeds
# LedgerChange: Current.user and the job's permissions are unchanged.
module LedgerAttributed
  extend ActiveSupport::Concern

  included do
    attr_accessor :ledger_actor_id

    before_enqueue { self.ledger_actor_id ||= (Current.user || Current.ledger_actor)&.id }
    around_perform do |job, block|
      Current.set(ledger_actor: User.find_by(id: job.ledger_actor_id)) { block.call }
    end
  end

  def serialize
    super.merge("ledger_actor_id" => ledger_actor_id)
  end

  def deserialize(job_data)
    super
    self.ledger_actor_id = job_data["ledger_actor_id"]
  end
end
