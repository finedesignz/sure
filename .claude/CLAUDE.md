<!-- GSD:project-start source:PROJECT.md -->

## Project

**Sure Bookkeeping Fork**

A fork of the open-source Sure personal-finance app (`we-promise/sure`, Rails) extended into a bookkeeping tool for a small business that keeps a single set of books. It keeps everything Sure already does (accounts, bank sync, imports, categorization, reports) and adds what is needed to close a period and hand clean books to an accountant: reconciliation and review checks, an audit trail with a closing date, 1099 and spend reports, exports, and one-way sync of transactions into QuickBooks Online and QuickBooks Desktop.

**Core Value:** At the end of a period the books can be handed to an accountant with confidence: every transaction is accounted for, and each one reaches QuickBooks exactly once.

### Constraints

- **Tech stack**: Rails, Hotwire, Postgres, Sidekiq as upstream ships them; new dependencies need a strong reason -- `AGENTS.md`, and to stay mergeable with upstream
- **Compatibility**: fork changes must survive regular merges from `upstream/main` -- upstream moves fast (287 commits in two weeks)
- **Data safety**: QuickBooks sync is one-way and send-once; a duplicate ledger entry is a defect -- wrong books are worse than late books
- **Data safety**: migrations must not alter or drop existing data without explicit owner approval
- **Rollout**: new features ship behind the preview-feature gate (`docs/llm-guides/gating-a-preview-feature.md`); synced accounts are off by default and start on the connect day
- **Quality gate**: a PR merges only when CI and QC pass on its current head; a failed or missing QC is not a pass
- **Security**: no secrets in the repo; Intuit credentials are per-member and encrypted at rest
- **UI**: design-system tokens and `DS::*` components only; user-facing strings through `t()`

<!-- GSD:project-end -->

<!-- GSD:stack-start source:codebase/STACK.md -->

## Technology Stack

## Languages

- Ruby 3.4.13 (`.ruby-version`, `Dockerfile` ARG `RUBY_VERSION`) - Rails app in `app/`, `lib/`, `config/`
- JavaScript (ES modules, no bundler) - Stimulus controllers in `app/javascript/controllers/` (~146 files), utilities in `app/javascript/`
- Dart / Flutter (SDK >=3.3.0 <4.0.0, Flutter >=3.27.0) - mobile app in `mobile/` (`mobile/pubspec.yaml`)
- Rust + TypeScript (Tauri 2, Vite 6) - desktop shell in `desktop/` (`desktop/src-tauri/`, `desktop/package.json`; `@tauri-apps/cli` ^2.1.0)
- ERB, Tailwind CSS 4 - views in `app/views/`, ViewComponents in `app/components/`

## Runtime

- MRI Ruby 3.4.13 with YJIT (`config/initializers/enable_yjit.rb`), jemalloc and libvips in the image
- Docker image based on `ruby:3.4.13-slim` (`Dockerfile`); also installs `poppler-utils` (pdftoppm for PDF vision) and `postgresql-client-18` (`bin/sure-backup` pg_dump)
- Bundler (`Gemfile`, `Gemfile.lock` present)
- npm for dev tooling only (`package.json`, `package-lock.json`); JS is served via importmap (`config/importmap.rb`), not bundled
- Pub (Flutter) for `mobile/pubspec.lock`

## Frameworks

- Rails 8.1.4.1 (`~> 8.1.0`) - web framework
- Puma 7.2.3 - app server
- Hotwire: `turbo-rails` 2.0.16, `stimulus-rails`, `importmap-rails`, `propshaft` asset pipeline
- `view_component` 4.14.0 + `lookbook` 2.3.11 - components in `app/components/` (design system `DS::*`)
- `tailwindcss-rails` 4.2.3 - tokens in `app/assets/tailwind/sure-design-system.css`
- Sidekiq 8.0.5 + `sidekiq-cron` + `sidekiq-unique-jobs` - background jobs (`config/sidekiq.yml`, `config/schedule.yml`, `Procfile.dev`)
- Doorkeeper (OAuth2 provider), Pundit (authorization), `rack-attack` (throttling), `rack-cors`
- `aasm` state machines, `pagy` pagination, `rails-settings-cached`, `activerecord-import`
- D3 7.9 pinned via importmap (charts, Sankey)
- Minitest ~> 6.1 + `minitest-mock`, Mocha, VCR, WebMock, `climate_control`, SimpleCov (`test/`)
- Capybara + Selenium (system tests)
- RSpec + rswag (`spec/`) for OpenAPI docs only, output `docs/api/openapi.yaml`
- Biome ^1.9.3 (`biome.json`) for JS lint/format; `bin/tokens.mjs` builds design tokens
- RuboCop (`rubocop-rails-omakase`), `erb_lint`, `i18n-tasks`, Brakeman, `bundler-audit`
- Foreman + `Procfile.dev` (web, css, worker)
- Profiling: `vernier`, `rack-mini-profiler`, `stackprof`, `derailed_benchmarks`
- Helm chart in `charts/sure/`; Compose examples `compose.example.yml`, `compose.example.ai.yml`

## Key Dependencies

- `pg` ~> 1.5 - PostgreSQL adapter (`config/database.yml`)
- `redis` ~> 5.4 (5.4.0) - cache, Sidekiq, Action Cable in production (`config/cable.yml`: `async` in development, `test` in test, `redis` in production); Sentinel supported. Compose uses `redis:latest`
- `ruby-openai` 8.1.0, `anthropic` ~> 1.0 (1.43.0), `ruby_llm` ~> 2.2 (2.2.3) - LLM clients
- `plaid` 41.0.0, `stripe` 15.3.0 - banking and billing SDKs
- `omniauth` 2.2 with `omniauth_openid_connect`, `omniauth-google-oauth2`, `omniauth-github`, `omniauth-saml`
- `webauthn` ~> 3.4, `rotp`, `rqrcode`, `jwt`, `bcrypt` - passkeys, MFA, tokens
- `web-push` ~> 3.1, `apnotic` ~> 1.8 - push notifications (web + APNs)
- `faraday` (+ retry, multipart), `httparty`, `octokit` - HTTP clients
- `aws-sdk-s3` ~> 1.208, `google-cloud-storage` ~> 1.59, `image_processing` + `ruby-vips`
- `sentry-ruby/rails/sidekiq`, `posthog-rails`, `logtail-rails`, `skylight`, `opentelemetry-sdk` + `opentelemetry-exporter-otlp`
- `pdf-reader`, `rubyzip`, `csv`, `rchardet`, `redcarpet`, `countries`, `bech32`

## Configuration

- Env vars read via `ENV[...]`/`ENV.fetch` across `config/`, `app/models/`, `lib/`; `dotenv-rails` in dev and production
- `.env*` files may exist; contents not read
- App mode (`managed` vs `self_hosted`) is set in `config/application.rb` from `SELF_HOSTED` or `SELF_HOSTING_ENABLED` (both `"true"`)
- Key groups: `SELF_HOSTED`, `SELF_HOSTING_ENABLED`, `OIDC_*`, `AUTH_*`, `APP_DOMAIN`/`APP_URL`, `RAILS_MASTER_KEY`, `ACTIVE_RECORD_ENCRYPTION_*`, `DB_HOST`/`POSTGRES_*`, `REDIS_URL`/`REDIS_SENTINEL_*`, `SMTP_*`, `LLM_*`/`OPENAI_*`/`ANTHROPIC_*`, `ACTIVE_STORAGE_SERVICE`
- Auth providers configured in `config/auth.yml` (generic OIDC, Google, GitHub, SAML) and `config/initializers/auth.rb`, `omniauth.rb`
- Per-provider initializers in `config/initializers/` (e.g. `plaid_config.rb`, `snaptrade.rb`, `truelayer.rb`, `wise.rb`, `langfuse.rb`); `config/initializers/ruby_llm.rb` is comment-only (no global RubyLLM config; each request builds a per-endpoint `RubyLLM.context` in `app/models/ai/transport/ruby_llm_adapter.rb`, per `docs/llm-guides/ai-pipeline.md`)
- AI transports (`app/models/ai/transport/{base,compatible,anthropic,ruby_llm_adapter}.rb`) take an `Ai::Config::Endpoint` and never read ENV/`Setting`; `app/models/provider/openai.rb` and `anthropic.rb` remain the registry LLM providers (`Provider::Registry` `:llm` concept)
- `Dockerfile`, `config/storage.yml` (local Disk, S3 `amazon`/`cloudflare`/`generic_s3`, GCS `google`), `config/sidekiq.yml` (queues `scheduled`(10), `high_priority`(4), `medium_priority`(2), `low_priority`, `default`; capsule `ai_chat` = `ai_interactive`; capsule `ai` = `ai_high_priority`, `ai_prompt`, `ai_background`, `ai_low_priority`)
- `config/schedule.yml` cron jobs (20): clean_syncs, process_financekit_inbox, requeue_vector_store_index_polls, run_security_health_checks, sync_hourly, recover_push_deliveries, deliver_ai_generations, sync_scheduled_items, sync_property_valuations, clean_data, clean_debug_log_entries, clean_inactive_families, clean_sessions, refresh_demo_family, generate_recurring_occurrences, weekly_cleanup, generate_insights, sweep_expired_goal_pledges, refresh_maintained_goal_targets, backfill_account_logos
- `config/llm_pricing.yml` LLM cost table

## Platform Requirements

- Ruby 3.4.13, PostgreSQL (18 in compose), Redis, libvips, Node (Biome only)
- Do not run `rails server`/migrations automatically (see `AGENTS.md`)
- Docker image `ghcr.io/we-promise/sure` with `web` + `worker` + `db` (postgres:18) + `redis` + optional `backup`/`backup-offsite` (rclone) services (`compose.example.yml`); Helm chart `charts/sure/` (CloudNativePG option) for Kubernetes
- Mobile: iOS TestFlight, Google Play; Desktop: Tauri release (`.github/workflows/`)

<!-- GSD:stack-end -->

<!-- GSD:conventions-start source:CONVENTIONS.md -->

## Conventions

## Naming Patterns

- Ruby: `snake_case.rb`, one class per file, path mirrors constant (`app/models/budget_category.rb` -> `BudgetCategory`).
- Namespaced API controllers: `app/controllers/api/v1/accounts_controller.rb` -> `Api::V1::AccountsController`.
- Concerns: `app/models/concerns/*.rb` (e.g. `accountable.rb`, `currency_normalizable.rb`).
- Tests: `*_test.rb` mirroring `app/` under `test/`; OpenAPI specs `spec/requests/api/v1/*_spec.rb`.
- JS: `app/javascript/**/*.js`, Stimulus controllers; JS tests `test/javascript/*_test.mjs`.

## Code Style

- `.editorconfig`: UTF-8, LF, spaces, indent 2.
- Ruby: two-space indent (`Layout/IndentationStyle: spaces`), double-quoted strings (`rubocop-rails-omakase`, ERB lint enforces `Style/StringLiterals: double_quotes`). Array literals use spaces inside brackets: `[ "read" ]`, `[ :get, :post ]` (omakase; `db/schema.rb` excluded).
- `# frozen_string_literal: true` appears on API controllers/tests and specs; not universal.
- JS: Biome (`biome.json`), double quotes, formatter uses editorconfig, scope `./app/javascript/**/*.js`.
- `bin/rubocop` (inherits `rubocop-rails-omakase`) plus custom cops in `lib/rubocop/cop/sure/`:
- `bundle exec erb_lint ./app/**/*.erb` (`.erb_lint.yml`): a `Rubocop` linter limited to `Style/StringLiterals` (double quotes) plus a `DeprecatedClasses` rule banning raw palette classes (`text-gray-*`, `bg-gray-*`, `border-gray-*`, `text-white`, `bg-white`, ...) with replacement suggestions. Required by the pre-PR checklist but NOT run by `.github/workflows/ci.yml`.
- `npm run lint` = `biome lint`; `npm run format:check` / `npm run format` for formatting; CI `lint_js` runs `npm run lint` only. `npm run tokens:check` verifies the generated design-token CSS.
- `bin/brakeman --no-pager` for security; `bundle exec bundler-audit check --update` (CI `scan_ruby`; advisory matches and DB-update failures fail the job - fix dependencies, no blanket ignores).

## Architecture Conventions (from `AGENTS.md`)

- Business logic in models, concerns, POROs; thin controllers. No domain logic in ERB.
- Use `Current.user` / `Current.family`, never `current_user` / `current_family`. Preserve family tenancy and authorization boundaries (e.g. `family.accounts`, `Current.user.accessible_accounts` in `app/controllers/accounts_controller.rb`).
- Prefer Rails built-ins and existing dependencies; new gems need strong justification.
- Controllers use `before_action` with `only:` lists, `include` concerns (`StreamExtensions`, `Periodable`), and constants for class-level declarations.
- Models include `Monetizable` and use `monetize :field` for money attributes (`app/models/budget_category.rb`).
- Do not start `rails server`, touch `tmp/restart.txt`, run `rails credentials`, or auto-run migrations. New migrations use the current Rails migration version.

## Import Organization

## UI Conventions (`docs/llm-guides/design-system.md`)

- Use functional tokens from `app/assets/tailwind/sure-design-system.css` (`bg-container`, `text-primary`, `border-primary`, `bg-warning/10`, `text-destructive`). No raw Tailwind palette classes or hex literals.
- Check `app/components/DS/` first (`DS::Alert`, `DS::Button`, `DS::Disclosure`, `DS::Dialog`, `DS::Menu`, ...) before hand-building an alert, badge, button, disclosure, dialog or input. Propose a new `DS::*` primitive when the same hand-built shape appears at least twice in a diff with no DS equivalent, before the second copy lands.
- Icons via the `icon` helper (`app/helpers/application_helper.rb`), never `lucide_icon` directly; raw SVG only inside DS primitives.
- All user-facing strings through `t()`; `test/i18n_test.rb` enforces locale consistency.
- Prefer scale tokens over arbitrary pixel values when one fits.
- Adding styles to `app/assets/tailwind/sure-design-system.css` or `app/assets/tailwind/application.css` requires explicit permission.
- Tables: render with `DS::Table` (`app/components/DS/table.rb`), never hand-written `<table>`; one `with_column` per column; `numeric: true` for figures, `align: :right` for other right-hand columns, `inset: true` inside a card, `sticky_header: true` for long tables, pass `label:` whenever the table can scroll; column blocks return markup or a String (call `to_s` on numbers).
- Form actions: single action ends in `f.submit` (full-width primary `DS::Button` on `styled_form_with`); Cancel plus primary is a right-aligned pair of default-size buttons (Cancel `variant: :secondary` or `:ghost`, then primary with `type: :submit`; never `f.submit` in a pair); destructive action uses `variant: :destructive` as a `DS::Button` with `full_width: true`; keep default size (`size: :sm` is 28px tall); `DS::Dialog#with_action` renders the row when buttons do not submit a form; amount inputs stay left-aligned.
- Review severity: DS reuse and repeated-shape violations are escalated to close/rewrite; token, icon/SVG, localization and scale violations are request-changes. Other UI rules: `docs/llm-guides/ui.md`.

## API Conventions

- Endpoints in `app/controllers/api/v1/`; runtime auth is Doorkeeper OAuth or `X-Api-Key` (scopes such as `read`, `read_write`). The API-key-only rule applies only to the behavioral tests and rswag docs specs (guide, line 3).
- Base controller `app/controllers/api/v1/base_controller.rb` centralizes errors with `rescue_from` (`RecordNotFound` -> not found, `ParameterMissing` -> bad request, `InvalidFilterError`, `QueryError`, Doorkeeper errors -> unauthorized). Error body shape: `{ "error": "unauthorized", ... }`.
- Post-commit checklist after every API endpoint commit (`docs/llm-guides/api-endpoint-consistency.md`):

## Error Handling

- Controllers/jobs rescue specific exceptions and log: `Rails.logger.error("... #{e.class}: #{e.message}")`.
- Support-relevant failures and partial provider responses use `DebugLogEntry.capture(...)` with provider/source metadata and family/account-provider context (see `app/controllers/coinspot_items_controller.rb`, `app/controllers/credit_cards_controller.rb`; guide `docs/llm-guides/providers.md`).
- Do not use broad catch-alls in actions without calling shared guards from a `before_action` (note in `base_controller.rb`).

## Logging

## Comments

- Comment non-obvious intent, constraints and current behavior only. No implementation diaries or issue/PR history (belongs in commits/PRs). Update or remove stale comments (`AGENTS.md`).
- Class-level header comments explain subsystem purpose (`app/models/budget_category.rb`).

## Function Design

## Module Design

## Commits and PRs

<!-- GSD:conventions-end -->

<!-- GSD:architecture-start source:ARCHITECTURE.md -->

## Architecture

## System Overview

```text

```

## Component Responsibilities

| Component | Responsibility | File |
|-----------|----------------|------|
| Family | Tenant root; owns accounts, users, settings, provider connections | `app/models/family.rb` |
| Current | Request context: `Current.user`, `Current.family` | `app/models/current.rb` |
| Account | Balance holder with delegated `accountable` type | `app/models/account.rb`, `app/models/concerns/accountable.rb` |
| Entry / Entryable | Dated amount delegating to Transaction, Trade, Valuation | `app/models/entry.rb`, `app/models/entryable.rb` |
| Balance / Holding materializers | Rebuild daily balance and holding history | `app/models/balance/materializer.rb`, `app/models/holding/materializer.rb` |
| Syncable / Sync | Background sync scheduling and state tree | `app/models/concerns/syncable.rb`, `app/models/sync.rb` |
| Account::Syncer / Family::Syncer | Per-account and per-family sync orchestration | `app/models/account/syncer.rb`, `app/models/family/syncer.rb` |
| Provider::Registry | Runtime selection of exchange_rates / securities / llm / property_valuations providers | `app/models/provider/registry.rb` |
| ProviderImportAdapter | Normalizes provider payloads into accounts/entries | `app/models/account/provider_import_adapter.rb` |
| Transfer | Pairs inflow/outflow transactions across accounts | `app/models/transfer.rb`, `app/models/family/auto_transfer_matchable.rb` |
| Rule engine | Conditions/actions for transaction enrichment | `app/models/rule.rb`, `app/models/rule/` |
| Assistant / Ai | LLM chat, categorization, routing, judgements | `app/models/assistant.rb`, `app/models/ai/` |
| Import | CSV/QIF/Mint/YNAB/Monarch/PDF/Sure imports | `app/models/import.rb` and `*_import.rb` |
| Policies | Pundit authorization | `app/policies/` |
| DS components | Design-system ViewComponents | `app/components/DS/` |

## Pattern Overview

- Business logic in models, concerns and POROs organized by trait (`account.balance_series`, not `AccountSeries.new(account).call`).
- Delegated types: `Account -> accountable` (Depository, Investment, Crypto, Property, Vehicle, OtherAsset, CreditCard, Loan, OtherLiability); `Entry -> entryable` (Transaction, Trade, Valuation).
- Per-provider triplet: `<provider>_item` (connection), `<provider>_account` (provider account payload), `<provider>_entry`/processor; plus `Family::<Provider>Connectable` concern and `<Provider>ItemsController`.
- Multi-currency: amounts keep their own currency; `Money` never auto-converts (`lib/money.rb`, `lib/money/`); cash sign convention: negative = inflow.
- Modes: `managed` and `self_hosted` via `Rails.application.config.app_mode` (`config/application.rb`).

## Layers

- Purpose: server-rendered ERB + ViewComponent + Stimulus
- Location: `app/views`, `app/components`, `app/javascript/controllers`
- Depends on: controllers, helpers, `app/assets/tailwind/sure-design-system.css`
- Used by: browsers, PWA (`app/controllers/pwa_controller.rb`)
- Purpose: thin request handling, auth, params
- Location: `app/controllers` (web), `app/controllers/api/v1` (JSON API), `app/controllers/admin`, `app/controllers/settings`
- Contains: concerns for auth (`authentication.rb`), account authorization, feature guards, AI consent, auto-sync
- Used by: routes in `config/routes.rb`
- Purpose: external access with Doorkeeper OAuth or `X-Api-Key`; rate-limited
- Location: `app/controllers/api/v1/base_controller.rb`, `app/controllers/mcp_controller.rb` (`POST /mcp`), `app/controllers/oauth/`
- Docs: `spec/requests/api/v1/` (rswag, docs only), `docs/api/`, `docs/hosting/mcp.md`
- Purpose: all business rules
- Location: `app/models` and `app/models/concerns`
- Depends on: `lib/money`, provider clients, `Setting` (rails-settings-cached)
- Purpose: sync, import, AI, notifications, cleanup
- Location: `app/jobs`, schedule in `config/schedule.yml` (sidekiq-cron), `app/services/cron_scheduler.rb`, `auto_sync_scheduler.rb`, `market_data_scheduler.rb`
- PostgreSQL via ActiveRecord, `db/schema.rb` (version `2026_12_09_100000`, 170 `create_table` entries; core tables `families`, `users`, `accounts`, `entries`, `transactions`, `trades`, `valuations`, `balances`, `holdings`, `securities`, `transfers`, `categories`, `tags`, `merchants`, `rules`, `budgets`, `imports`, `chats`, `messages`, `syncs`, `account_providers`, `plaid_items` all present), 544 `.rb` files in `db/migrate`; encrypted attributes (`app/models/concerns/encryptable.rb`, `lib/active_record_encryption_config.rb`); data migrations in `app/data_migrations/`.

## Data Flow

### Provider sync path

### Manual entry / import

### AI assistant

## Key Abstractions

## Entry Points

## Architectural Constraints

- **Threading:** Puma web + separate Sidekiq worker processes; sidekiq-unique-jobs for dedupe.
- **Global state:** `Current` (`app/models/current.rb`); `Setting` via rails-settings-cached; `Provider::Registry` runtime resolution.
- **Tenancy:** everything scoped by `Current.family`; account-level sharing (`app/models/account_share.rb`, `app/policies/account_policy.rb`).
- **Currency:** mixed-currency arithmetic raises `Money::CurrencyMismatchError` in dev/test; convert with `exchange_to(currency, date:)`.
- **No server/migration runs by agents:** per `AGENTS.md`.

## Anti-Patterns

### Service-object directories

### `current_user` / `current_family`

### Raw Tailwind palette / direct `lucide_icon`

### Calling Provider::Registry throughout business logic

## Error Handling

## Cross-Cutting Concerns

## Validated Capabilities (already delivered)

- Accounts: `resources :accounts` + `accountable_sparklines` (`routes.rb:719`) + `balance_sheet` (`:891`); `Account`/`Accountable` types per `docs/llm-guides/architecture.md`; sharing via `account_shares` table and `AccountShare`.
- Transactions: categories, tags, `family_merchants` (`:545`), splits (`resource :split`, `:620`, `Transaction::Splittable`), attachments (`:624`, `transaction_attachments_controller.rb`), transfers with merge (`:486`), bulk delete/update (`:610`/`:612`), pending-duplicate merges (`:622`), filtering via `Transaction::Search`/`EntrySearch` (no standalone search route).
- Recurring transactions and bills: `recurring_transactions`, `bills` (`:644`), ICS `bills_feed` (`:657`), `recurring_allocations`/`recurring_occurrences` controllers.
- Investments: trades, holdings, lots (`resources :lots`, `HoldingLot`, `HoldingLotDisposal`, `:595`), securities, `resource :portfolio` (`:505`), `unlock_cost_basis` (`:589`).
- Budgets and `budget_categories`, goals with pledges (`:518`, `:534`), `resource :plan` hub (`:502`), `cash_flows_controller.rb` (`dashboard/cash_flow`, `:368`), `reports` (`:493`), `insights` (`:708`). Sankey rendering is in `app/views/pages/dashboard.html.erb`.
- Retirement: `RetirementPlan` + `RetirementPlan::Projection` models and `retirement_plans` table exist (`User has_one :retirement_plan`) but no route or controller references them - model layer only, not a user-facing capability.
- Rules engine: `rules`, `rule_runs` (`:861`), `Rule::ActionExecutor::BayesCategorize` and `Family::BayesCategorizer`, AI categorization.
- Sync providers (each has a route and an `*_item` model): Plaid (US/EU), SimpleFIN, Akahu, Binance, Brex, Coinbase, CoinSpot, CoinStats, Enable Banking, FinanceKit, Fio, IBKR, Indexa Capital, Kraken, Lunchflow, Mercury, Monobank, on-chain wallets, Questrade, Redbark, Sharesight, SnapTrade, Sophtron, Trade Republic, Trading212, TrueLayer, UP, Wise.
- Market data: `Provider::Registry` concepts `:exchange_rates`, `:securities`, `:llm`, `:property_valuations`; securities order `twelve_data yahoo_finance tiingo eodhd alpha_vantage mfapi binance_public moex_public tinkoff_invest mansa`; Frankfurter for FX.
- Imports: `resources :imports`, `import/uploads` (`:572`), model classes `TransactionImport`, `TradeImport`, `AccountImport`, `CategoryImport`, `MerchantImport`, `RuleImport`, `QifImport`, `MintImport`, `YnabImport`, `MonarchImport`, `ActualImport`, `PdfImport` (`:583`), `SureImport`; `account_statements` (`:777`); `family_exports` (`:346`); family reset/`reset_with_sample_data` (`:400`-`:401`).
- AI: chats/messages with `Assistant` function tools (`app/models/assistant/function/`, about 55 files incl. support modules), external assistant (`disconnect_external_assistant`, `:428`), `VectorStore` + `search_family_files` tool (no dedicated vector-store route; wired via `imports_controller.rb`), `llm_usages` table and `/api/v1/usage`, `POST /mcp` (`:1074`).
- API: `namespace :api` (`:825`) with `/api/v1` resources: accounts, account_statements, balances, budgets, budget_categories, categories, merchants, rules, rule_runs, securities, security_prices, tags, transactions (+split), trades, holdings, transfers, rejected_transfers, valuations, recurring_transactions, family_exports, imports, import_sessions, usage, cash_flow, spending_vs_normal, balance_sheet, insights, push_subscriptions, family_settings, syncs, provider_connections, chats, messages, currencies, impersonation_sessions, plaid_items; Doorkeeper OAuth + API keys; rswag UI at `/api-docs` (`:312`).
- Auth: password reset (`:395`), MFA (`:301`), passkeys (`passkey_sessions_controller.rb`, `webauthn_credentials` table), SSO via `admin/sso_providers_controller.rb` + `SsoProvider`/`omniauth_provider_registry.rb` (OIDC/SAML/Google/GitHub), invitations (`:816`) and invite codes (`:814`), impersonation (`:929`), Stripe subscription (`:463`) + `POST /webhooks/stripe`.
- Notifications: web push (`web_push_subscriptions`, `:22`), APNs (`app/services/apns/client.rb`, `mobile_devices` table), insight notifications (`DeliverInsightNotificationJob`).
- Clients: Flutter `mobile/`, Tauri `desktop/`, PWA (`pwa#service_worker`, `pwa#manifest`, `:1083`-`:1084`).
- Ops: Docker/Helm (`compose.example.yml`, `charts/`), `admin/system_health_controller.rb`, Sidekiq Web at `/sidekiq` (`:322`), Lookbook at `/design-system` (`:309`, non-production), health at `/up`.

<!-- GSD:architecture-end -->

<!-- GSD:skills-start source:skills/ -->

## Project Skills

No project skills found. Add skills to any of: `.claude/skills/`, `.agents/skills/`, `.cursor/skills/`, `.github/skills/`, or `.codex/skills/` with a `SKILL.md` index file.
<!-- GSD:skills-end -->

<!-- GSD:workflow-start source:GSD defaults -->

## GSD Workflow Enforcement

Before using Edit, Write, or other file-changing tools, start work through a GSD command so planning artifacts and execution context stay in sync.

Use these entry points:

- `/gsd-quick` for small fixes, doc updates, and ad-hoc tasks
- `/gsd-debug` for investigation and bug fixing
- `/gsd-execute-phase` for planned phase work

Do not make direct repo edits outside a GSD workflow unless the user explicitly asks to bypass it.
<!-- GSD:workflow-end -->

<!-- GSD:profile-start -->

## Developer Profile

> Profile not yet configured. Run `/gsd-profile-user` to generate your developer profile.
> This section is managed by `generate-claude-profile` -- do not edit manually.
<!-- GSD:profile-end -->
