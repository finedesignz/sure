# Technology Stack

**Analysis Date:** 2026-12-14

## Languages

**Primary:**
- Ruby 3.4.13 (`.ruby-version`, `Dockerfile` ARG `RUBY_VERSION`) - Rails app in `app/`, `lib/`, `config/`
- JavaScript (ES modules, no bundler) - Stimulus controllers in `app/javascript/controllers/` (~146 files), utilities in `app/javascript/`

**Secondary:**
- Dart / Flutter (SDK >=3.3.0 <4.0.0, Flutter >=3.27.0) - mobile app in `mobile/` (`mobile/pubspec.yaml`)
- Rust + TypeScript (Tauri 2, Vite 6) - desktop shell in `desktop/` (`desktop/src-tauri/`, `desktop/package.json`; `@tauri-apps/cli` ^2.1.0)
- ERB, Tailwind CSS 4 - views in `app/views/`, ViewComponents in `app/components/`

## Runtime

**Environment:**
- MRI Ruby 3.4.13 with YJIT (`config/initializers/enable_yjit.rb`), jemalloc and libvips in the image
- Docker image based on `ruby:3.4.13-slim` (`Dockerfile`); also installs `poppler-utils` (pdftoppm for PDF vision) and `postgresql-client-18` (`bin/sure-backup` pg_dump)

**Package Manager:**
- Bundler (`Gemfile`, `Gemfile.lock` present)
- npm for dev tooling only (`package.json`, `package-lock.json`); JS is served via importmap (`config/importmap.rb`), not bundled
- Pub (Flutter) for `mobile/pubspec.lock`

## Frameworks

**Core:**
- Rails 8.1.4.1 (`~> 8.1.0`) - web framework
- Puma 7.2.3 - app server
- Hotwire: `turbo-rails` 2.0.16, `stimulus-rails`, `importmap-rails`, `propshaft` asset pipeline
- `view_component` 4.14.0 + `lookbook` 2.3.11 - components in `app/components/` (design system `DS::*`)
- `tailwindcss-rails` 4.2.3 - tokens in `app/assets/tailwind/sure-design-system.css`
- Sidekiq 8.0.5 + `sidekiq-cron` + `sidekiq-unique-jobs` - background jobs (`config/sidekiq.yml`, `config/schedule.yml`, `Procfile.dev`)
- Doorkeeper (OAuth2 provider), Pundit (authorization), `rack-attack` (throttling), `rack-cors`
- `aasm` state machines, `pagy` pagination, `rails-settings-cached`, `activerecord-import`
- D3 7.9 pinned via importmap (charts, Sankey)

**Testing:**
- Minitest ~> 6.1 + `minitest-mock`, Mocha, VCR, WebMock, `climate_control`, SimpleCov (`test/`)
- Capybara + Selenium (system tests)
- RSpec + rswag (`spec/`) for OpenAPI docs only, output `docs/api/openapi.yaml`

**Build/Dev:**
- Biome ^1.9.3 (`biome.json`) for JS lint/format; `bin/tokens.mjs` builds design tokens
- RuboCop (`rubocop-rails-omakase`), `erb_lint`, `i18n-tasks`, Brakeman, `bundler-audit`
- Foreman + `Procfile.dev` (web, css, worker)
- Profiling: `vernier`, `rack-mini-profiler`, `stackprof`, `derailed_benchmarks`
- Helm chart in `charts/sure/`; Compose examples `compose.example.yml`, `compose.example.ai.yml`

## Key Dependencies

**Critical:**
- `pg` ~> 1.5 - PostgreSQL adapter (`config/database.yml`)
- `redis` ~> 5.4 (5.4.0) - cache, Sidekiq, Action Cable in production (`config/cable.yml`: `async` in development, `test` in test, `redis` in production); Sentinel supported. Compose uses `redis:latest`
- `ruby-openai` 8.1.0, `anthropic` ~> 1.0 (1.43.0), `ruby_llm` ~> 2.2 (2.2.3) - LLM clients
- `plaid` 41.0.0, `stripe` 15.3.0 - banking and billing SDKs
- `omniauth` 2.2 with `omniauth_openid_connect`, `omniauth-google-oauth2`, `omniauth-github`, `omniauth-saml`
- `webauthn` ~> 3.4, `rotp`, `rqrcode`, `jwt`, `bcrypt` - passkeys, MFA, tokens
- `web-push` ~> 3.1, `apnotic` ~> 1.8 - push notifications (web + APNs)
- `faraday` (+ retry, multipart), `httparty`, `octokit` - HTTP clients

**Infrastructure:**
- `aws-sdk-s3` ~> 1.208, `google-cloud-storage` ~> 1.59, `image_processing` + `ruby-vips`
- `sentry-ruby/rails/sidekiq`, `posthog-rails`, `logtail-rails`, `skylight`, `opentelemetry-sdk` + `opentelemetry-exporter-otlp`
- `pdf-reader`, `rubyzip`, `csv`, `rchardet`, `redcarpet`, `countries`, `bech32`

## Configuration

**Environment:**
- Env vars read via `ENV[...]`/`ENV.fetch` across `config/`, `app/models/`, `lib/`; `dotenv-rails` in dev and production
- `.env*` files may exist; contents not read
- App mode (`managed` vs `self_hosted`) is set in `config/application.rb` from `SELF_HOSTED` or `SELF_HOSTING_ENABLED` (both `"true"`)
- Key groups: `SELF_HOSTED`, `SELF_HOSTING_ENABLED`, `OIDC_*`, `AUTH_*`, `APP_DOMAIN`/`APP_URL`, `RAILS_MASTER_KEY`, `ACTIVE_RECORD_ENCRYPTION_*`, `DB_HOST`/`POSTGRES_*`, `REDIS_URL`/`REDIS_SENTINEL_*`, `SMTP_*`, `LLM_*`/`OPENAI_*`/`ANTHROPIC_*`, `ACTIVE_STORAGE_SERVICE`
- Auth providers configured in `config/auth.yml` (generic OIDC, Google, GitHub, SAML) and `config/initializers/auth.rb`, `omniauth.rb`
- Per-provider initializers in `config/initializers/` (e.g. `plaid_config.rb`, `snaptrade.rb`, `truelayer.rb`, `wise.rb`, `langfuse.rb`); `config/initializers/ruby_llm.rb` is comment-only (no global RubyLLM config; each request builds a per-endpoint `RubyLLM.context` in `app/models/ai/transport/ruby_llm_adapter.rb`, per `docs/llm-guides/ai-pipeline.md`)
- AI transports (`app/models/ai/transport/{base,compatible,anthropic,ruby_llm_adapter}.rb`) take an `Ai::Config::Endpoint` and never read ENV/`Setting`; `app/models/provider/openai.rb` and `anthropic.rb` remain the registry LLM providers (`Provider::Registry` `:llm` concept)

**Build:**
- `Dockerfile`, `config/storage.yml` (local Disk, S3 `amazon`/`cloudflare`/`generic_s3`, GCS `google`), `config/sidekiq.yml` (queues `scheduled`(10), `high_priority`(4), `medium_priority`(2), `low_priority`, `default`; capsule `ai_chat` = `ai_interactive`; capsule `ai` = `ai_high_priority`, `ai_prompt`, `ai_background`, `ai_low_priority`)
- `config/schedule.yml` cron jobs (20): clean_syncs, process_financekit_inbox, requeue_vector_store_index_polls, run_security_health_checks, sync_hourly, recover_push_deliveries, deliver_ai_generations, sync_scheduled_items, sync_property_valuations, clean_data, clean_debug_log_entries, clean_inactive_families, clean_sessions, refresh_demo_family, generate_recurring_occurrences, weekly_cleanup, generate_insights, sweep_expired_goal_pledges, refresh_maintained_goal_targets, backfill_account_logos
- `config/llm_pricing.yml` LLM cost table

## Platform Requirements

**Development:**
- Ruby 3.4.13, PostgreSQL (18 in compose), Redis, libvips, Node (Biome only)
- Do not run `rails server`/migrations automatically (see `AGENTS.md`)

**Production:**
- Docker image `ghcr.io/we-promise/sure` with `web` + `worker` + `db` (postgres:18) + `redis` + optional `backup`/`backup-offsite` (rclone) services (`compose.example.yml`); Helm chart `charts/sure/` (CloudNativePG option) for Kubernetes
- Mobile: iOS TestFlight, Google Play; Desktop: Tauri release (`.github/workflows/`)

---

*Stack analysis: 2026-12-14*
