class AutoMatchTransfersJob < ApplicationJob
  include LedgerAttributed

  queue_as :medium_priority

  def perform(family)
    family.auto_match_transfers!
  end
end
