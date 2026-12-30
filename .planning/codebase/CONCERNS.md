# Codebase Concerns

**Analysis Date:** 2026-12-14

Method: greps and targeted reads (no app/test/scanner runs). Every item was confirmed against the cited file and line on 2026-12-14; counts were re-measured the same day.

## Tech Debt

**Fork-vs-upstream maintenance:**
- Issue: `origin` is `https://github.com/finedesignz/sure.git`, `upstream` is `https://github.com/we-promise/sure.git`. Measured 2026-12-14 after `git fetch upstream` and `git fetch origin`: `git rev-list --left-right --count upstream/main...HEAD` = `46 0` (the fork's `main` is 46 commits behind `upstream/main` and 0 ahead) and `origin/main...HEAD` = `0 0` (in sync with the fork's own remote). The fork carries no local-only commits yet; the risk is the growing gap to upstream. Upstream churn is large: 544 migrations in `db/migrate`, `db/schema.rb` at 3522 lines, 209 top-level model files (1135 `.rb` files under `app/models`), so any fork-local change risks painful conflicts.
- Files: `db/schema.rb`, `db/migrate/`, `config/routes.rb`, `app/models/`
- Impact: fork-only migrations collide with upstream timestamps and schema.rb.
- Fix approach: keep fork changes in isolated files and concerns, never edit historical migrations, rebase on upstream on a schedule, and run `git fetch upstream` before any analysis.

**Scaffolded-but-unfinished provider code (template TODOs left in):**
- Issue: `app/models/mercury_item.rb` still carries "TODO: Implement ..." scaffold comments (lines 38, 49, 56, 76, 112, 145, 155), though it does call `MercuryItem::Importer`. `app/models/indexa_capital_account/activities_processor.rb` keeps "TODO: Customize ..." markers (lines 7, 72, 95, 106, 135, 162, 169) next to template-style guesses: `data[:type] || data[:activity_type]` (line 73), `data[:symbol] || data[:ticker]` (line 96), `data[:units]` / `data[:quantity]` (line 107). The field mappings are confirmed template fallbacks, not verified against the Indexa Capital API.
- Impact: provider data may be mis-mapped silently.
- Fix approach: verify mappings against real provider payloads, then delete the TODOs.

**No-op connection cleanup:**
- Issue: `app/jobs/indexa_capital_connection_cleanup_job.rb` (`delete_connection`) has a `# TODO: Implement API call to delete connection` and returns `nil` ("Placeholder until provider.delete_connection is implemented"); it never calls the provider API. `app/jobs/redbark_connection_cleanup_job.rb` likewise only logs.
- Impact: when an Indexa Capital item is deleted, remote authorizations are not revoked.
- Fix approach: implement `provider.delete_connection`, or remove the job and its enqueue sites.

**Provider sprawl (29 `*_item.rb` models) with duplicated structure:**
- Files: `app/models/*_item.rb`, `app/models/*_item/importer.rb`, `app/controllers/*_items_controller.rb`
- Issue: each provider repeats item, account, importer, processor and controller code. Controllers repeat the `accountable_type.constantize` pattern (`app/controllers/indexa_capital_items_controller.rb:334`, `questrade_items_controller.rb:345`, `redbark_items_controller.rb:294`, `snaptrade_items_controller.rb:671`, `truelayer_items_controller.rb:136`). `app/controllers/provider_items_controller.rb` is the start of a shared abstraction.
- Fix approach: move remaining providers onto `ProviderItemsController` and its AccountFlow concerns.

**Stale-comment debt:** `config/application.rb:51` TODO about incremental localization; `app/components/DS/progress_ring.rb:21` TODO(#1899 follow-up) rename.

## Known Bugs

Confirmed behavior risk: `app/controllers/webhooks_controller.rb` has near-identical `plaid` (line 5) and `plaid_eu` (line 22) handlers; each does `rescue => error` (lines 16, 33), reports to Sentry, and renders `{ error: "Invalid webhook" }` with status 400 for any exception, including a failure inside `PlaidItem::WebhookProcessor#process` after the signature validated. A transient processing error is therefore indistinguishable from an invalid signature in the response Plaid sees. (`stripe`, line 39, rescues only `JSON::ParserError` and `Stripe::SignatureVerificationError`.)

## Security Considerations

**Hardcoded demo monitoring API key:**
- Risk: `ApiKey::DEMO_MONITORING_KEY` is a literal string constant in `app/models/api_key.rb`, and `app/models/demo/generator.rb` (line 256) prints it to stdout and creates it as a `read`-scope key. If demo data is seeded on a reachable instance, anyone who reads the source can authenticate with it.
- Current mitigation: excluded from `ApiKey.visible`, with a `before_destroy` guard.
- Recommendation: confirm that demo generation is never run on production; generate the key per environment.

**ActiveRecord Encryption is optional:**
- Files: `config/application.rb:59` (keys applied only if `credentials.active_record_encryption` is present), `config/initializers/encryption_warning.rb`, `app/models/api_key.rb` (`if encryption_ready?`)
- Risk: on self-hosted installs without credentials, 189 `encrypts` declarations (grep count) are conditionally disabled, so provider tokens and API keys sit in plaintext at rest. Only a startup warning is emitted.
- Recommendation: require encryption keys for any fork deployment (set the env vars; never commit values).

**CSRF skipped on public endpoints:**
- Files: `app/controllers/webhooks_controller.rb`, `app/controllers/mcp_controller.rb`, `app/controllers/oauth_registration_controller.rb`, `app/controllers/oauth_metadata_controller.rb`, `app/controllers/enable_banking_items_controller.rb:6` (`:callback` only), `app/controllers/api/v1/base_controller.rb:43`
- Risk: each relies on its own auth (signature, API key or OAuth token). Open dynamic client registration (`oauth_registration_controller.rb`) and the MCP endpoint are the largest surface; review both.
- Current mitigation: Rack::Attack (`config/initializers/rack_attack.rb`) and API-key rate limiting (`check_api_key_rate_limit`).

**Unscoped finds in admin controllers:** `app/controllers/admin/families_controller.rb:6`, `admin/users_controller.rb:195`, `admin/sso_providers_controller.rb:108` and others use `Model.find(params[:id])`. Confirmed gated: all seven controllers in `app/controllers/admin/` inherit `Admin::BaseController`, whose `before_action :require_super_admin!` redirects non-super-admins; `families_controller.rb` also calls `authorize family`.

**Family tenancy:** most API controllers use scoped lookups (`accounts_scope.find`, `family.categories.find`). Comments in `app/controllers/api/v1/splits_controller.rb:220` note that Transaction's `belongs_to :category` and `:merchant` are unscoped, so cross-family UUIDs must be validated explicitly. This pattern is easy to miss in new endpoints.

**Dynamic constantization:** `app/controllers/api/v1/imports_controller.rb:70`, `app/controllers/import/mappings_controller.rb:30` and `app/controllers/settings/providers_controller.rb:106` call `constantize` on request-derived strings. `app/controllers/api/v1/imports_controller.rb:70` constantizes only after the type was checked against `Import.api_creatable_types` (error `invalid_import_type` otherwise); each new site must be allowlisted the same way.

**Raw SQL:** `app/data_migrations/balance_component_migrator.rb` uses `connection.execute` with static SQL; 32 lines in `app` and `lib` match `connection\.execute|exec_query|find_by_sql`. `html_safe` appears in `app/components/DS/toggle.html.erb:8` and `app/helpers/entries_helper.rb:53`; the latter joins rendered `entries/entry_group` partial output (escaped by the partial), not raw user strings.

## Performance Bottlenecks

**Very large report and importer classes:**
- Files: `app/controllers/reports_controller.rb` (1660 lines), `app/models/portfolio/daily_returns.rb` (1418), `app/models/investment_statement.rb` (1580), `app/models/goal.rb` (1673)
- Cause: heavy computation in controllers and models. Two jobs exist to hide the cost: `app/jobs/warm_reports_cache_job.rb` builds each member's most-opened Reports views after a family sync (enqueued by `ApplyRulesJob`), and `app/jobs/rebuild_report_job.rb` rebuilds a stale cached Reports view while the member keeps seeing the old one (queued by `ReportsController#index` through `PageCache`, once per cooldown).
- Improvement path: extract query objects and rely on the cache layer.

**Blocking sleep in a client:** `app/models/provider/trade_republic_client.rb:746-751` calls `sleep` (up to 30s) inside HTTP retry. In a Sidekiq thread this occupies a worker; concurrency is small (default `RAILS_MAX_THREADS=3`, per `config/sidekiq.yml`).

**Bulk operations:** 220 `update_all`/`delete_all` call sites in `app` skip callbacks and validations. Audit when adding family-scoped data.

## Fragile Areas

**Provider importers/processors (largest files):**
- Files: `app/models/provider/trade_republic_client.rb` (2040), `app/models/wise_item/importer.rb` (2037), `app/models/enable_banking_item/importer.rb` (1766), `app/models/simplefin_item/importer.rb` (1572), `app/models/account/provider_import_adapter.rb` (1363), `app/models/trade_republic_account/activities_processor.rb` (1237), `app/controllers/sophtron_items_controller.rb` (1227)
- Why fragile: provider-specific edge cases (currency "XXX", masked card numbers, pending transactions) are encoded as inline special cases. Changes in `provider_import_adapter.rb` affect every provider.
- Safe modification: follow `docs/llm-guides/providers.md`; use `DebugLogEntry.capture`; add tests per provider.

**Large core models:** `app/models/user.rb` (1254), `account.rb` (1173), `entry.rb` (1165), `family.rb` (1020), `import.rb` (1027), `recurring_transaction.rb` (1256), `family/data_importer.rb` (1997), `family/data_exporter.rb` (1056). `Family` is the tenancy root; schema changes ripple widely.

**Sidekiq queue topology:** `config/sidekiq.yml` uses AI capsules, `RAILS_AI_MAX_THREADS`, and a `Ai::LaneFetch` custom fetch strategy. `config/sidekiq.yml` lines 19-20 say `Ai::LaneFetch` also drains the pre-lane queues (`ai_high_priority`, `ai_low_priority`) "for one release"; they should be removed once drained. 93 `.rb` files in `app/jobs`; the per-provider `*_connection_cleanup_job` files (`indexa_capital`, `redbark`, `snaptrade`) repeat one skeleton: find the item, return if absent, log, check shared authorization, call the provider, `rescue => e` with `Rails.logger.warn` and no re-raise.

**Initializer sprawl:** 51 files in `config/initializers`, many provider-specific (`fio.rb`, `monobank.rb`, `trading212.rb`, `truelayer.rb`, `redbark.rb`, `snaptrade.rb`, `simplefin.rb`). Boot-time ordering matters (`config/application.rb:78-83` documents a Rack::Attack railtie ordering issue).

## Scaling Limits

- Default Sidekiq concurrency is 3 minus AI threads (`config/sidekiq.yml`), so syncs for many provider items serialize. Chart config is in `charts/`.
- `db/schema.rb` has 170 tables; no table partitioning (`partition` does not appear in `db/schema.rb`).

## Dependencies at Risk

- `Gemfile` has no git-sourced gems (grep for `github:`/`git:`/`branch:` returned nothing). Runtime/framework pins: Ruby 3.4.13 (`.ruby-version`), Rails 8.1.4.1, Puma 7.2.3, Sidekiq 8.0.5 (`Gemfile.lock`); `connection_pool` is pinned `~> 2.5` because 3.0 breaks Sidekiq 8.x (`Gemfile`), and `lookbook` is pinned to 2.3.11 for an upstream issue.
- Many third-party provider APIs (Plaid, SimpleFIN, SnapTrade, Enable Banking, Wise, Trade Republic) can change; the Trade Republic client (`app/models/provider/trade_republic_client.rb`, 2040 lines) drives a websocket and needs app-emulation settings (`TRADE_REPUBLIC_WAF_TOKEN`, `TRADE_REPUBLIC_DEVICE_ID`, `TRADE_REPUBLIC_APP_VERSION`, `TRADE_REPUBLIC_USER_AGENT`) and a `WafRequired` error class, which marks it as a consumer-app integration, not a documented public API.
- Mobile (`mobile/`, Flutter) and desktop (`desktop/`) apps ship with the repo; CI workflows `flutter-build.yml`, `desktop-release.yml`, `google-play-upload.yml` add maintenance load for a fork.

## Missing Critical Features

- Remote revocation on Indexa Capital item removal (see Tech Debt).
- Plaid webhook error handling distinguishes no failure classes (see Known Bugs).

## Test Coverage Gaps

- Tests: 1525 `*_test.rb` files in `test/` and 36 `*_spec.rb` files in `spec/`. Skipped tests: 73 statement-level `skip` calls, all in `test/` (40 files), counted with the regex `^\s*skip(\s|\(|$)` over every `.rb` file in `test/` and `spec/`; 0 `pending`/`xit`/`xdescribe`/`xcontext`/`xspecify` in `spec/` (regex `^\s*(pending|xit|xdescribe|xcontext|xspecify)(\s|\(|$)`). The earlier ~4,047 figure was a raw word grep and is withdrawn. Some of the 73 are environment gates (for example encryption tests skip unless `Encryptable.encryption_ready?`, and `test/e2e/ai` skips unless `AI_E2E=1`).
- Coverage of per-provider importers rests on VCR cassettes plus `test/support/provider_*` lifecycle contract tests; admin authorization is enforced in one place (`Admin::BaseController`).
- Priority: High for provider importers and family-boundary checks on new API endpoints; Medium elsewhere.
- Per repo rules (`AGENTS.md`), required checks (Minitest, Rubocop/erb_lint, Biome, Brakeman) run in CI; they were not run here.

---

*Concerns audit: 2026-12-14*
