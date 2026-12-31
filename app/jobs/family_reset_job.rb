class FamilyResetJob < ApplicationJob
  queue_as :low_priority

  def perform(family, load_sample_data_for_email: nil)
    Family::FinancialDataReset.new(
      family: family,
      dry_run: false,
      confirmed: true
    ).call

    if load_sample_data_for_email.present?
      # Generated sample data is nobody's edit.
      LedgerAttributed.unattended do
        Demo::Generator.new.generate_new_user_data_for!(family.reload, email: load_sample_data_for_email)
      end
    else
      family.sync_later
    end
  end
end
