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
    impersonator = if change.impersonator
      LedgerChange.impersonator_name(change.impersonator) || t("ledger_changes.support")
    elsif change.impersonator_id
      change.impersonator_name.presence || t("ledger_changes.support")
    end
    return name unless impersonator

    t("ledger_changes.impersonated", name: name, impersonator: impersonator)
  end

  def ledger_change_amount(change, value = change.amount, currency = change.currency)
    change.display_amount(value, currency).format
  rescue Money::Currency::UnknownCurrencyError
    amount = change.entry_type == "Valuation" ? value : -value
    "#{currency} #{number_with_delimiter(amount.to_s("F"))}"
  end

  private
    def ledger_change_value(change, field, value, currency: nil)
      return t("ledger_changes.blank_value") if value.nil? || value == ""

      case field
      when "date" then l(Date.iso8601(value.to_s), format: :long)
      when "amount" then ledger_change_amount(change, BigDecimal(value.to_s), currency || change.currency)
      when "excluded" then t("ledger_changes.boolean.#{value}")
      when "kind" then value.to_s.humanize
      else value.to_s
      end
    end
end
