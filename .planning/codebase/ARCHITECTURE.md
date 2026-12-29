<!-- refreshed: 2026-12-14 -->
# Architecture

**Analysis Date:** 2026-12-14

## System Overview

```text
┌─────────────────────────────────────────────────────────────────────┐
│                          Clients                                     │
├───────────────┬──────────────────┬──────────────┬───────────────────┤
│ Web (Hotwire) │ Flutter mobile   │ Tauri desktop│ External API/MCP  │
│ `app/views`   │ `mobile/`        │ `desktop/`   │ `/api/v1`, `/mcp` │
└───────┬───────┴────────┬─────────┴──────┬───────┴─────────┬─────────┘
        ▼                ▼                ▼                 ▼
┌─────────────────────────────────────────────────────────────────────┐
│ Controllers (thin) `app/controllers`, `app/controllers/api/v1`,      │
│ concerns `app/controllers/concerns`, policies `app/policies`         │
└───────────────────────────────┬─────────────────────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────────┐
│ Domain models + concerns + POROs `app/models` (no service layer)     │
│ Family > Account(accountable) > Entry(entryable) / Balance / Holding │
│ Syncable/Sync, Provider::Registry, Rule, Assistant, Ai::*            │
└───────────────┬────────────────────────────────┬────────────────────┘
                ▼                                ▼
┌───────────────────────────┐   ┌─────────────────────────────────────┐
│ Sidekiq jobs `app/jobs`   │   │ Providers (Plaid, SimpleFIN, 30+    │
│ cron `config/schedule.yml`│   │ banks/brokers/crypto, LLMs, prices) │
└─────────────┬─────────────┘   └─────────────────────────────────────┘
              ▼
┌─────────────────────────────────────────────────────────────────────┐
│ PostgreSQL `db/schema.rb` (170 tables), Redis (Sidekiq/cache)        │
└─────────────────────────────────────────────────────────────────────┘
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

**Overall:** Rails 8.1 monolith, "fat model / skinny controller", Hotwire (Turbo + Stimulus) server-rendered UI, Sidekiq background work. No `app/services` business layer by convention (`app/services/` only holds schedulers/rate limiters).

**Key Characteristics:**
- Business logic in models, concerns and POROs organized by trait (`account.balance_series`, not `AccountSeries.new(account).call`).
- Delegated types: `Account -> accountable` (Depository, Investment, Crypto, Property, Vehicle, OtherAsset, CreditCard, Loan, OtherLiability); `Entry -> entryable` (Transaction, Trade, Valuation).
- Per-provider triplet: `<provider>_item` (connection), `<provider>_account` (provider account payload), `<provider>_entry`/processor; plus `Family::<Provider>Connectable` concern and `<Provider>ItemsController`.
- Multi-currency: amounts keep their own currency; `Money` never auto-converts (`lib/money.rb`, `lib/money/`); cash sign convention: negative = inflow.
- Modes: `managed` and `self_hosted` via `Rails.application.config.app_mode` (`config/application.rb`).

## Layers

**Presentation (web):**
- Purpose: server-rendered ERB + ViewComponent + Stimulus
- Location: `app/views`, `app/components`, `app/javascript/controllers`
- Depends on: controllers, helpers, `app/assets/tailwind/sure-design-system.css`
- Used by: browsers, PWA (`app/controllers/pwa_controller.rb`)

**Controllers:**
- Purpose: thin request handling, auth, params
- Location: `app/controllers` (web), `app/controllers/api/v1` (JSON API), `app/controllers/admin`, `app/controllers/settings`
- Contains: concerns for auth (`authentication.rb`), account authorization, feature guards, AI consent, auto-sync
- Used by: routes in `config/routes.rb`

**API/MCP:**
- Purpose: external access with Doorkeeper OAuth or `X-Api-Key`; rate-limited
- Location: `app/controllers/api/v1/base_controller.rb`, `app/controllers/mcp_controller.rb` (`POST /mcp`), `app/controllers/oauth/`
- Docs: `spec/requests/api/v1/` (rswag, docs only), `docs/api/`, `docs/hosting/mcp.md`

**Domain:**
- Purpose: all business rules
- Location: `app/models` and `app/models/concerns`
- Depends on: `lib/money`, provider clients, `Setting` (rails-settings-cached)

**Background:**
- Purpose: sync, import, AI, notifications, cleanup
- Location: `app/jobs`, schedule in `config/schedule.yml` (sidekiq-cron), `app/services/cron_scheduler.rb`, `auto_sync_scheduler.rb`, `market_data_scheduler.rb`

**Persistence:**
- PostgreSQL via ActiveRecord, `db/schema.rb` (version `2026_12_09_100000`, 170 `create_table` entries; core tables `families`, `users`, `accounts`, `entries`, `transactions`, `trades`, `valuations`, `balances`, `holdings`, `securities`, `transfers`, `categories`, `tags`, `merchants`, `rules`, `budgets`, `imports`, `chats`, `messages`, `syncs`, `account_providers`, `plaid_items` all present), 544 `.rb` files in `db/migrate`; encrypted attributes (`app/models/concerns/encryptable.rb`, `lib/active_record_encryption_config.rb`); data migrations in `app/data_migrations/`.

## Data Flow

### Provider sync path

1. Scheduler or user triggers `Family#sync_later` / `Syncable#sync_later` (`app/models/concerns/syncable.rb`, `app/jobs/sync_job.rb`, `sync_hourly_job.rb`)
2. `Family::Syncer` fans out to each `*_item` and manual accounts (`app/models/family/syncer.rb`)
3. Provider item import fetches payload; processors normalize via `Account::ProviderImportAdapter` (`app/models/account/provider_import_adapter.rb`)
4. `Account::Syncer` imports market data, materializes balances/holdings (`app/models/account/syncer.rb`, `app/models/balance/materializer.rb`)
5. Transfers auto-matched, rules applied (`Family::AutoTransferMatchable`, `ApplyRulesJob`)
6. UI updates via Turbo Stream broadcasts

### Manual entry / import

1. Controller (`transactions_controller.rb`, `imports_controller.rb`) creates Entry or Import
2. `ImportJob` / `ImportSessionJob` publishes rows (`app/jobs/import_job.rb`)
3. Entry change calls `Entry#sync_account_later`

### AI assistant

1. `ChatsController`/`MessagesController` create a message -> `AssistantResponseJob`
2. `Assistant` (builtin or external) with function tools (`app/models/assistant/function/`), providers via `Provider::Registry` (OpenAI, Anthropic)
3. `Ai::*` pipeline (router, requester, gate, generation runs) handles categorization, merchant detection, PDF reading; prompts in `app/prompts/`

**State Management:** server state in Postgres; ephemeral request state in `Current`; Stimulus controllers hold UI state; Redis for Sidekiq/cache.

## Key Abstractions

**Accountable / Entryable:** delegated-type pattern, `app/models/concerns/accountable.rb`, `app/models/entryable.rb`.
**Provider concepts:** `app/models/provider/*_concept.rb` (SecurityConcept, ExchangeRateConcept, LLMConcept, PropertyValuationConcept); providers inherit `Provider` and return `Provider::Response` via `with_provider_response` (`app/models/provider.rb`).
**Provider adapters:** `app/models/provider/*_adapter.rb`, loaded by `app/services/provider_loader.rb`.
**Money / Series / Period:** `lib/money.rb`, `app/models/series.rb`, `app/models/period.rb`, `app/models/trend.rb`.
**Rule registry:** `app/models/rule/registry/`, `condition_filter/`, `action_executor/`.

## Entry Points

**Web:** `config/routes.rb` root `pages#dashboard`; `app/controllers/application_controller.rb`.
**API:** `namespace :api` (`config/routes.rb` ~line 825) -> `app/controllers/api/v1/*`.
**MCP:** `POST /mcp` -> `app/controllers/mcp_controller.rb`.
**Jobs:** `bundle exec sidekiq`, `Procfile.dev` (web, css, worker).
**Admin/ops:** `namespace :admin`, `/sidekiq` (Sidekiq::Web), `/design-system` Lookbook (non-prod), `/api-docs` (rswag).

## Architectural Constraints

- **Threading:** Puma web + separate Sidekiq worker processes; sidekiq-unique-jobs for dedupe.
- **Global state:** `Current` (`app/models/current.rb`); `Setting` via rails-settings-cached; `Provider::Registry` runtime resolution.
- **Tenancy:** everything scoped by `Current.family`; account-level sharing (`app/models/account_share.rb`, `app/policies/account_policy.rb`).
- **Currency:** mixed-currency arithmetic raises `Money::CurrencyMismatchError` in dev/test; convert with `exchange_to(currency, date:)`.
- **No server/migration runs by agents:** per `AGENTS.md`.

## Anti-Patterns

### Service-object directories
**What happens:** logic extracted to `app/services/Foo.call`.
**Why it's wrong:** conflicts with the model-centric convention in `docs/llm-guides/architecture.md`.
**Do this instead:** add a concern/PORO under `app/models/<model>/`.

### `current_user` / `current_family`
**Do this instead:** `Current.user` / `Current.family`.

### Raw Tailwind palette / direct `lucide_icon`
**Do this instead:** functional tokens in `app/assets/tailwind/sure-design-system.css`, `DS::*` components, `icon` helper.

### Calling Provider::Registry throughout business logic
**Do this instead:** use the model's `Provided` concern (e.g. `app/models/exchange_rate/provided.rb`).

## Error Handling

**Strategy:** Provider calls return `Provider::Response`; failures raise inside `with_provider_response`. Syncs record errors on `Sync`; support-relevant failures logged with `DebugLogEntry.capture` (`app/models/debug_log_entry.rb`). Sentry for exceptions (`sentry-rails`, `sentry-sidekiq`).

## Cross-Cutting Concerns

**Logging:** Rails logger, logtail, OpenTelemetry/Langfuse (`lib/langfuse_tracing.rb`), PostHog.
**Validation:** DB constraints first, ActiveRecord for form errors, complex rules in Ruby.
**Authentication:** session cookies (`app/controllers/concerns/authentication.rb`), MFA (`mfa_controller.rb`), passkeys/WebAuthn, OIDC/SAML/Google/GitHub SSO (`app/models/sso_provider.rb`, `omniauth_provider_registry.rb`), Doorkeeper OAuth + API keys (`app/models/api_key.rb`) for the API; Pundit authorization.
**i18n:** `t()` everywhere; `test/i18n_test.rb`.

## Validated Capabilities (already delivered)

Each line below was confirmed against a route in `config/routes.rb` plus an implementing controller/model (checked 2026-12-14).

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

---

*Architecture analysis: 2026-12-14*
