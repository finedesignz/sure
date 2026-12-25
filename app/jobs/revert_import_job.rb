class RevertImportJob < ApplicationJob
  include LedgerAttributed

  queue_as :medium_priority

  def perform(import)
    import.revert
  end
end
