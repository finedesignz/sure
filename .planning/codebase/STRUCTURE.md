# Codebase Structure

**Analysis Date:** 2026-12-14

## Directory Layout

```
sure/
├── app/
│   ├── assets/             # Tailwind (`assets/tailwind/sure-design-system.css`), images, fonts
│   ├── channels/           # ActionCable
│   ├── components/         # ViewComponents: `DS/` primitives, `UI/`, goals/, settings/, provider_item/
│   ├── constraints/        # Route constraints
│   ├── controllers/        # Web controllers; `api/v1/`, `admin/`, `settings/`, `concerns/`, `oauth/`
│   ├── data_migrations/    # Data-only migrations (balance_component_migrator.rb)
│   ├── helpers/
│   ├── javascript/         # `controllers/` (Stimulus), `services/`, `utils/`, `shims/`
│   ├── jobs/               # Sidekiq/ActiveJob (ai/, vector_store/, simplefin_item/, wise_item/)
│   ├── mailers/
│   ├── middleware/
│   ├── models/             # Domain layer (~100 top-level + per-model subdirs and concerns/)
│   ├── policies/           # Pundit
│   ├── prompts/            # LLM prompt templates
│   ├── services/           # Schedulers, rate limiters, provider_loader, apns (not business logic)
│   ├── validators/
│   └── views/              # ERB templates
├── bin/                    # Binstubs
├── charts/                 # Helm chart
├── config/                 # `routes.rb` (1127 lines), `schedule.yml`, locales, initializers
├── db/                     # `schema.rb` (170 tables), `migrate/` (~544)
├── design/                 # Design assets
├── desktop/                # Tauri desktop app (src, src-tauri)
├── docs/                   # `llm-guides/`, `api/`, `hosting/`, `providers/`, `roadmap.md`
├── lib/                    # `money.rb`, `money/`, `feature_flags.rb`, `calver.rb`, `tasks/`, `rubocop/`
├── mobile/                 # Flutter app
├── script/, perf.rake      # Scripts
├── spec/                   # rswag OpenAPI doc specs only (`requests/api/v1`, `swagger_helper.rb`)
├── test/                   # Minitest suite mirroring app/
├── vendor/, public/, storage/
├── Procfile.dev            # web, css, worker
├── compose.example*.yml, Dockerfile
└── AGENTS.md, CLAUDE.md
```

## Directory Purposes

**`app/models/`:**
- Purpose: all domain logic; one dir per model for sub-classes/concerns (`app/models/account/`, `app/models/family/`, `app/models/rule/`)
- Provider families: `<provider>_item.rb`, `<provider>_account.rb`, `<provider>_entry/`, `<provider>_item/` (e.g. `plaid_item.rb`, `simplefin_item/`, `wise_item/`)
- Provider clients/adapters: `app/models/provider/` (`<name>.rb`, `<name>_adapter.rb`, `*_concept.rb`, `registry.rb`)
- Key files: `family.rb`, `account.rb`, `entry.rb`, `transaction.rb`, `sync.rb`, `import.rb`, `budget.rb`, `goal.rb`, `rule.rb`, `assistant.rb`

**`app/models/concerns/`:** shared traits (`accountable.rb`, `syncable.rb`, `monetizable.rb`, `enrichable.rb`, `encryptable.rb`).

**`app/models/ai/`, `app/models/assistant/`:** AI pipeline and assistant tools (`assistant/function/`).

**`app/controllers/api/v1/`:** JSON API; inherits `base_controller.rb`.

**`app/controllers/concerns/`:** auth, feature guards, AutoSync, API usage tracking.

**`app/components/DS/`:** design-system primitives (Button, Dialog, Menu, Alert, Tabs...) with co-located `.html.erb` and `*_controller.js`.

**`app/javascript/controllers/`:** Stimulus controllers, `<name>_controller.js`.

**`test/`:** Minitest by layer: `models`, `controllers`, `components`, `jobs`, `integration`, `system`, `services`, `lib`, `javascript`, `fixtures`, `vcr_cassettes`, `architecture`, `e2e`.

## Key File Locations

**Entry Points:**
- `config/routes.rb`: all routes (web, `/api/v1`, `/mcp`, `/admin`, `/sidekiq`)
- `app/controllers/application_controller.rb`: web base
- `app/controllers/api/v1/base_controller.rb`: API base
- `config/schedule.yml`: cron jobs

**Configuration:**
- `config/application.rb` (app_mode), `config/initializers/`, `biome.json`, `Gemfile`, `package.json`

**Core Logic:**
- `app/models/account/syncer.rb`, `app/models/family/syncer.rb`, `app/models/balance/materializer.rb`
- `app/models/provider/registry.rb`, `app/models/account/provider_import_adapter.rb`
- `lib/money.rb`

**Schema:** `db/schema.rb`

**Testing:** `test/test_helper.rb`, `test/fixtures/`, `spec/swagger_helper.rb`

**Docs/guides:** `docs/llm-guides/README.md`, `architecture.md`, `providers.md`, `ai-pipeline.md`, `testing.md`, `design-system.md`

## Naming Conventions

**Files:** `snake_case.rb`; controllers `<plural>_controller.rb`; Stimulus `<name>_controller.js`; ViewComponent `name.rb` + `name.html.erb`; jobs `<verb>_<noun>_job.rb`; tests `<name>_test.rb`.
**Classes:** `CamelCase`; namespaced models live in `app/models/<namespace>/` (e.g. `Account::Syncer`); provider tables `<provider>_items`, `<provider>_accounts`.
**JS:** `lowerCamelCase` vars, `PascalCase` classes; Biome formatting.
**Directories:** snake_case, mirror class namespaces.

## Where to Add New Code

**New feature (domain):** model/concern in `app/models/<model>/`; thin controller in `app/controllers/`; routes in `config/routes.rb`; views in `app/views/<resource>/`; tests in `test/models/` and `test/controllers/`.
**New sync provider:** follow `docs/llm-guides/providers.md`: `<p>_item`, `<p>_account`, processor, `Provider::<P>` + `<P>Adapter` in `app/models/provider/`, `Family::<P>Connectable`, `<P>ItemsController`, routes (use `concern :provider_items`), migrations, locales.
**New securities provider:** `docs/llm-guides/adding-a-securities-provider.md`.
**New API endpoint:** `app/controllers/api/v1/`, Minitest in `test/controllers/api/v1/`, doc-only rswag in `spec/requests/api/v1/`, regenerate `docs/api/openapi.yaml`.
**New UI component:** `app/components/DS/` for primitives; check existing first; tokens only.
**Stimulus controller:** `app/javascript/controllers/<name>_controller.js`.
**Background job:** `app/jobs/<name>_job.rb`; cron entry in `config/schedule.yml` with `active_job: true`.
**AI prompt/feature:** `app/prompts/`, `app/models/ai/`, per `docs/llm-guides/ai-pipeline.md`.
**Utilities:** `lib/` (framework-agnostic) or a model concern.
**Migrations:** `db/migrate/` using current Rails version; never run automatically.

## Special Directories

**`db/migrate/`:** generated, committed; historical versions left intact.
**`spec/`:** documentation-only rswag; behavior tests belong in `test/`.
**`test/vcr_cassettes/`:** recorded HTTP, committed.
**`tmp/`, `log/`, `storage/`:** runtime, not committed.
**`mobile/`, `desktop/`:** separate client apps with own toolchains.

---

*Structure analysis: 2026-12-14*
