module LedgerChangesHelper
  def ledger_change_lines(change)
    # The old amount was in the old currency. An old entry without one was in
    # its account's.
    currency_before = change.field_changes.key?("currency") ? change.field_changes.dig("currency", 0) || change.account.currency : change.currency

    change.field_changes.map do |field, (before, after)|
      t("ledger_changes.field_change",
        field: t("ledger_changes.fields.#{field}", default: field.humanize),
        before: ledger_change_value(change, field, before, currency: currency_before),
        after: ledger_change_value(change, field, after))
    end
  end

  def ledger_change_actor(change)
    name = change.user&.display_name || change.user_name || t("ledger_changes.automatic")
    impersonator = change.impersonator&.display_name || change.impersonator_name
    return name unless impersonator

    t("ledger_changes.impersonated", name: name, impersonator: impersonator)
  end

  private
    def ledger_change_value(change, field, value, currency: nil)
      return t("ledger_changes.blank_value") if value.nil? || value == ""

      case field
      when "date" then l(Date.iso8601(value.to_s), format: :long)
      when "amount" then change.display_amount(BigDecimal(value.to_s), currency || change.currency).format
      when "excluded" then t("ledger_changes.boolean.#{value}")
      when "kind" then value.to_s.humanize
      else value.to_s
      end
    end
end
