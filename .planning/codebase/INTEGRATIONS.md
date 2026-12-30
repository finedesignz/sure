# External Integrations

**Analysis Date:** 2026-12-14

## APIs & External Services

Provider framework: `app/models/provider.rb`, `app/models/provider/registry.rb`, `app/models/provider/factory.rb`, `app/models/provider/configurable.rb`, per-provider `*_item` models (e.g. `app/models/plaid_item/`), `*_adapter.rb` files, and `account_provider.rb`. Follow `docs/llm-guides/providers.md`.

**Bank aggregation / open banking:**
- Plaid (US) and Plaid EU - `app/models/provider/plaid.rb`, `plaid_eu_adapter.rb`, `plaid_sandbox.rb`; env `PLAID_CLIENT_ID`, `PLAID_SECRET`, `PLAID_ENV`, `PLAID_EU_*`; SDK `plaid`
- SimpleFIN (`simplefin.rb`), Lunch Flow (`lunchflow.rb`), Enable Banking (`enable_banking.rb`, `ENABLE_BANKING_CONSENT_DAYS`), TrueLayer (`truelayer.rb`), Akahu, Mercury, Brex, Redbark, Sophtron, Up, Wise (`WISE_BASE_URL`), Monobank, Fio (Czech), Mansa (`MANSA_API_KEY`)
- Initializers per provider in `config/initializers/` (`simplefin.rb`, `lunchflow.rb`, `enable_banking.rb`, `truelayer.rb`, `wise.rb`, `monobank.rb`, `fio.rb`, `redbark.rb`)

**Investments / crypto brokers:**
- SnapTrade (`SNAPTRADE_OAUTH_CLIENT_ID/SECRET`), Trading212, IBKR Flex (`ibkr_flex.rb`), Questrade, Sharesight, Indexa Capital (`INDEXA_API_TOKEN`), Trade Republic (`TRADE_REPUBLIC_*`), Coinbase, Binance, Kraken, CoinSpot, CoinStats
- On-chain: Etherscan/Routescan/Blockscout EVM explorers, mempool.space (`MEMPOOL_SPACE_URL`), Solana RPC (`SOLANA_RPC_URL`), Polkadot sidecar (`POLKADOT_SIDECAR_URL`), Cosmos REST (`COSMOS_REST_URL`), Jupiter token list; wallet adapter `onchain_wallet_adapter.rb`
- Apple FinanceKit via `financekit_adapter.rb` (mobile inbox, job `process_financekit_inbox`)

**Market data (securities / FX):**
- Yahoo Finance (`YAHOO_FINANCE_*`), Twelve Data, Tiingo, EODHD, Alpha Vantage, Frankfurter (FX), MFAPI (India), MOEX ISS, Tinkoff Invest, Binance public
- Mansa is a securities provider (`MANSA_API_KEY` or `Setting.mansa_api_key`), not a bank connector; the registry's `:securities` order is `twelve_data yahoo_finance tiingo eodhd alpha_vantage mfapi binance_public moex_public tinkoff_invest mansa` (`app/models/provider/registry.rb`)
- Registry concepts: `:exchange_rates`, `:securities`, `:llm`, `:property_valuations` (`Provider::Registry#for_concept`); selection via `SECURITIES_PROVIDER(S)`, `EXCHANGE_RATE_PROVIDER`; guide `docs/llm-guides/adding-a-securities-provider.md`

**Property / enrichment:**
- Rentcast, Realie, TerraScoutX, Chimnie (`*_API_KEY`, `*_URL`); Brand Fetch logos (`BRAND_FETCH_CLIENT_ID`)

**AI / LLM** (guide `docs/llm-guides/ai-pipeline.md`):
- Transports: `Ai::Transport.for(endpoint)` picks Compatible or Anthropic over RubyLLM (`app/models/ai/transport/{base,compatible,anthropic,ruby_llm_adapter,http}.rb`); transports never read ENV/`Setting`; RubyLLM never retries; usage rows in `llm_usages`
- OpenAI-compatible: `app/models/provider/openai.rb` (`OPENAI_ACCESS_TOKEN`, `OPENAI_URI_BASE`, `OPENAI_MODEL`, `OPENAI_EXTRA_HEADERS`); SDK `ruby-openai`
- Anthropic: `app/models/provider/anthropic.rb` (`ANTHROPIC_API_KEY`, `ANTHROPIC_ACCESS_TOKEN`, `ANTHROPIC_BASE_URL`, `ANTHROPIC_MODEL`)
- `config/initializers/ruby_llm.rb` is comment-only (no global config; contexts are built per endpoint in `ruby_llm_adapter.rb`); selector `LLM_PROVIDER`; `Provider::Registry#llm_provider_order`
- External assistant agent (`EXTERNAL_ASSISTANT_URL`, `EXTERNAL_ASSISTANT_TOKEN`), MCP server endpoint `POST /mcp`
- Vector store: Qdrant (`QDRANT_URL`, `QDRANT_API_KEY`), embeddings (`EMBEDDING_MODEL`, `EMBEDDING_DIMENSIONS`)
- Tracing: Langfuse (`LANGFUSE_*`, `config/initializers/langfuse.rb`), OpenTelemetry; instrumentation in `config/initializers/ai_instrumentation.rb`
- Also `JEV_*` endpoint vars (OpenAI-compatible variant)

**Billing:**
- Stripe (`STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `STRIPE_MONTHLY_PRICE_ID`, `STRIPE_ANNUAL_PRICE_ID`), SDK `stripe`

**Other:**
- GitHub via `octokit` (`app/models/provider/github.rb`); Apple APNs (`apnotic`, `APNS_ENABLED`); Web Push VAPID (`WEB_PUSH_VAPID_*`)

## Data Storage

**Databases:**
- PostgreSQL (18 in `compose.example.yml`)
  - Connection: `DB_HOST`, `DB_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` (`config/database.yml`)
  - Client: ActiveRecord; field encryption via `ACTIVE_RECORD_ENCRYPTION_*` (`config/initializers/active_record_encryption.rb`)
  - Backups: `bin/sure-backup`, `backup` and `backup-offsite` (rclone) compose services

**File Storage:**
- Active Storage (`config/storage.yml`): local Disk, AWS S3, Cloudflare R2, generic S3 (`GENERIC_S3_*`), Google Cloud Storage; selected by `ACTIVE_STORAGE_SERVICE`

**Caching:**
- Redis (`REDIS_URL`, `REDIS_PASSWORD`, Sentinel via `REDIS_SENTINEL_HOSTS`); cache store and Sidekiq broker (`config/environments/production.rb`)

## Authentication & Identity

**Auth Provider:**
- Custom session auth (bcrypt) with MFA (`rotp`), passkeys (`webauthn`, `WEBAUTHN_*`), plus OmniAuth SSO configured in `config/auth.yml`: generic OIDC (`omniauth_openid_connect`; `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_REDIRECT_URI`, extra providers `OIDC_<NAME>_*`), Google (`GOOGLE_OAUTH_CLIENT_ID/SECRET`), GitHub (`GITHUB_CLIENT_ID/SECRET`), SAML; DB-backed providers in `app/models/sso_provider.rb`, `AUTH_PROVIDERS_SOURCE`
- Doorkeeper OAuth2 provider (`config/initializers/doorkeeper.rb`); API key auth via `X-Api-Key` for `app/controllers/api/v1/`

## Monitoring & Observability

**Error Tracking:**
- Sentry (`SENTRY_DSN`, `config/initializers/sentry.rb`)

**Logs / Analytics:**
- Logtail/BetterStack (`LOGTAIL_API_KEY`, `LOGTAIL_INGESTING_HOST`), PostHog (`POSTHOG_KEY`, `POSTHOG_HOST`), Skylight (`SKYLIGHT_ENABLED`), Langfuse for LLM traces
- In-app `DebugLogEntry` capture (`DEBUG_LOG_RETENTION_DAYS`); health at `/up`

## CI/CD & Deployment

**Hosting:**
- Self-hosted via Docker Compose (`compose.example.yml`, `compose.example.ai.yml`), Helm chart `charts/sure/`; images on GHCR `ghcr.io/we-promise/sure`

**CI Pipeline:**
- GitHub Actions (`.github/workflows/`, 22 files): `ci.yml`, `pr.yml`, `publish.yml`, `ai-evals.yml`, `ai-e2e.yml`, `ai-live.yml`, `llm-evals.yml`, `llm-pricing.yml`, `backup-e2e.yml`, `chart-ci.yml`, `chart-release.yml`, `helm-publish.yml`, `mobile-ci.yml`, `mobile-build.yml`, `mobile-release.yml`, `flutter-build.yml`, `ios-testflight.yml`, `google-play-upload.yml`, `desktop-release.yml`, `pipelock.yml`, `sync-maybe-sure.yml`, `update-docs.yml`

## Environment Configuration

**Required env vars:**
- `SECRET_KEY_BASE`/`RAILS_MASTER_KEY`, `ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY`, `..._DETERMINISTIC_KEY`, `..._KEY_DERIVATION_SALT`, `DB_*`/`POSTGRES_*`, `REDIS_URL`, `APP_DOMAIN`; everything else optional per feature
- Email: `SMTP_ADDRESS`, `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `EMAIL_SENDER`

**Secrets location:**
- Environment variables / `.env.local` (never committed); `.env*` files not read here

## Webhooks & Callbacks

**Incoming:**
- `POST /webhooks/plaid`, `/webhooks/plaid_eu`, `/webhooks/stripe` (`config/routes.rb`)
- `POST /mcp` JSON-RPC endpoint for external AI assistants
- OAuth callbacks (OmniAuth, Doorkeeper, bank link redirects per provider)

**Outgoing:**
- Push notifications (APNs, Web Push); provider API calls from Sidekiq sync jobs

---

*Integration audit: 2026-12-14*
