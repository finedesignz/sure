class QuickbooksConnection::Syncer
  RATE_LIMIT_PAUSE = 2.minutes

  attr_reader :connection

  def initialize(connection)
    @connection = connection
  end

  # The counts of a run, stopped or not, stay on its Sync as the sync log.
  def perform_sync(sync)
    raise QuickbooksConnection::NotReady, I18n.t("quickbooks_connections.errors.not_ready") unless connection.ready? && connection.provider

    connection.refresh_company!
    poster = Quickbooks::Poster.new(connection, cancelled: -> { sync.cancel_requested? })
    begin
      stats = poster.post
    ensure
      sync.update!(sync_stats: (stats || poster.stats).stringify_keys)
    end
  rescue Provider::QuickbooksOnline::Error => e
    QuickbooksSyncJob.set(wait: RATE_LIMIT_PAUSE).perform_later(connection) if e.kind == :rate_limited
    DebugLogEntry.capture(
      category: "quickbooks_sync",
      level: e.kind == :rate_limited ? "info" : "warn",
      message: "QuickBooks sync stopped: #{e.message}",
      source: self.class.name,
      provider_key: "quickbooks",
      family: connection.family,
      metadata: { quickbooks_connection_id: connection.id, sync_id: sync.id, kind: e.kind, status: e.status, code: e.code }
    )
    raise
  end

  def perform_post_sync
    # Nothing in Sure changes when its books are sent.
  end
end
