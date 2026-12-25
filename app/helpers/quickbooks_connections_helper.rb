module QuickbooksConnectionsHelper
  QUICKBOOKS_SYNC_COUNTS = %w[posted failed blocked uncategorized unconfirmed_transfer foreign_currency].freeze

  # One log line: what a run sent and what it left for the user.
  def quickbooks_sync_summary(sync)
    stats = sync.sync_stats || {}
    counts = QUICKBOOKS_SYNC_COUNTS.filter_map do |key|
      t("quickbooks_connections.counts.#{key}", count: stats[key]) if stats[key].to_i.positive?
    end
    counts << t("quickbooks_connections.counts.nothing_new") if counts.empty? && sync.completed?

    [ *counts, sync.error ].compact_blank.join(" · ")
  end

  # What the first run would send, and what would wait.
  def quickbooks_preview(ledger)
    lines = ledger.lines
    period = t("quickbooks_connections.preview.period", from: l(lines.first.date, format: :long), to: l(lines.last.date, format: :long)) if lines.any?
    waiting = ledger.waiting.filter_map { |key, count| t("quickbooks_connections.counts.#{key}", count: count) if count.positive? }

    [ period, *waiting, t("quickbooks_connections.preview.start") ].compact.join(" · ")
  end

  # Whether to tell this admin that sending stopped because the sign-in lapsed.
  def quickbooks_sign_in_lapsed?
    Current.user&.admin? && preview_features_enabled? && Provider::QuickbooksOnline.configured? &&
      QuickbooksConnection.requires_update.exists?(family: Current.family, user: Current.user)
  end

  def quickbooks_sync_tone(sync)
    case sync.status
    when "completed" then :success
    when "failed", "stale" then :warning
    else :neutral
    end
  end
end
