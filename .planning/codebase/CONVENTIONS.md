# Coding Conventions

**Analysis Date:** 2026-12-14

Source of truth: `AGENTS.md`, `CONTRIBUTING.md`, `docs/llm-guides/architecture.md`, `docs/llm-guides/design-system.md`, `docs/llm-guides/api-endpoint-consistency.md`, `docs/llm-guides/development.md`, `docs/llm-guides/testing.md`, `.rubocop.yml`, `.erb_lint.yml`, `biome.json`, `.editorconfig`.

## Naming Patterns

**Files:**
- Ruby: `snake_case.rb`, one class per file, path mirrors constant (`app/models/budget_category.rb` -> `BudgetCategory`).
- Namespaced API controllers: `app/controllers/api/v1/accounts_controller.rb` -> `Api::V1::AccountsController`.
- Concerns: `app/models/concerns/*.rb` (e.g. `accountable.rb`, `currency_normalizable.rb`).
- Tests: `*_test.rb` mirroring `app/` under `test/`; OpenAPI specs `spec/requests/api/v1/*_spec.rb`.
- JS: `app/javascript/**/*.js`, Stimulus controllers; JS tests `test/javascript/*_test.mjs`.

**Functions/variables:** Ruby `snake_case`; JS `lowerCamelCase`.

**Types/classes:** Ruby `CamelCase`; JS `PascalCase`. Design-system components are namespaced `DS::*` (`app/components/DS/`).

## Code Style

**Formatting:**
- `.editorconfig`: UTF-8, LF, spaces, indent 2.
- Ruby: two-space indent (`Layout/IndentationStyle: spaces`), double-quoted strings (`rubocop-rails-omakase`, ERB lint enforces `Style/StringLiterals: double_quotes`). Array literals use spaces inside brackets: `[ "read" ]`, `[ :get, :post ]` (omakase; `db/schema.rb` excluded).
- `# frozen_string_literal: true` appears on API controllers/tests and specs; not universal.
- JS: Biome (`biome.json`), double quotes, formatter uses editorconfig, scope `./app/javascript/**/*.js`.

**Linting:**
- `bin/rubocop` (inherits `rubocop-rails-omakase`) plus custom cops in `lib/rubocop/cop/sure/`:
  - `Sure/SortedList` - keep designated lists sorted.
  - `Sure/NoAiEnv` - AI config must not be read from `ENV`; allowlist in `.rubocop.yml` only shrinks (guarded by `test/lib/rubocop/cop/sure/no_ai_env_test.rb`).
  - `Sure/NoPromptHeredoc` - prompts live in `app/prompts`, never heredocs in `app/models/ai/**` or controllers.
  - `Sure/AiOutsideCapsule` - model calls only inside AI jobs/capsules (`app/models/ai/capsule.rb`); eval runner is the only opt-out.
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

Ruby: Zeitwerk autoload, no manual requires in app code. Tests start with `require "test_helper"` (or `require "application_system_test_case"` for system tests). JS: Biome `organizeImports` enabled; importmap used for dependencies (`bin/importmap audit`).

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
  1. Minitest behavioral coverage in `test/controllers/api/v1/{resource}_controller_test.rb`: `ApiKey.create!` (read and read_write) with `api_headers(api_key)` = `{ "X-Api-Key" => api_key.display_key }`, no OAuth/Bearer; cover index/show (+ create/update/destroy), read-only key blocking writes (403), invalid params (422), invalid date (422), not found (404), missing auth (401). Model after `valuations_controller_test.rb` and `transactions_controller_test.rb`.
  2. rswag specs `spec/requests/api/v1/{resource}_spec.rb` are docs-only: no `expect`/`assert_*`, `run_test!` without custom assertion blocks; regenerate with `RAILS_ENV=test bundle exec rake rswag:specs:swaggerize` and also run `RAILS_ENV=test bundle exec rspec` (CI `test_api_docs` does); binary responses use `metadata[:response][:content]`, byte/content-type behavior stays in Minitest; documentation-only error cases may use `run_test! skip: ...`.
  3. Every rswag spec uses the same API-key setup (`ApiKey.generate_secure_key`, `ApiKey.create!(user:, name: 'API Docs Key', key:, scopes: %w[read_write], source: 'web')`, `let(:'X-Api-Key') { api_key.plain_key }`); no `Doorkeeper::Application`, `Doorkeeper::AccessToken` or `Authorization: "Bearer ..."`.
  Reusable schemas in `spec/swagger_helper.rb`; output `docs/api/openapi.yaml`. Verify without booting Rails: `ruby test/support/verify_api_endpoint_consistency.rb` and `... --compliance` (reports existing issues). Guard test: `test/api_endpoint_consistency_rule_test.rb`.

## Error Handling

- Controllers/jobs rescue specific exceptions and log: `Rails.logger.error("... #{e.class}: #{e.message}")`.
- Support-relevant failures and partial provider responses use `DebugLogEntry.capture(...)` with provider/source metadata and family/account-provider context (see `app/controllers/coinspot_items_controller.rb`, `app/controllers/credit_cards_controller.rb`; guide `docs/llm-guides/providers.md`).
- Do not use broad catch-alls in actions without calling shared guards from a `before_action` (note in `base_controller.rb`).

## Logging

`Rails.logger` with level methods (`error`, `warn`) and interpolated context; `DebugLogEntry.capture` for persisted diagnostics.

## Comments

- Comment non-obvious intent, constraints and current behavior only. No implementation diaries or issue/PR history (belongs in commits/PRs). Update or remove stale comments (`AGENTS.md`).
- Class-level header comments explain subsystem purpose (`app/models/budget_category.rb`).

## Function Design

Small model methods with intention-revealing names; controllers delegate to models. Return values favor query objects/`Money`-aware attributes over raw numerics.

## Module Design

Concerns for shared behavior (`app/models/concerns/`), POROs under `app/models/<domain>/`, provider adapters under `app/models/provider/`. No barrel files.

## Commits and PRs

Imperative subject <= 72 chars (e.g. "Add PATCH /api/v1/accounts/:id (#6148)"), rationale and issue refs in body, target `main`, small cohesive changes. Never commit secrets; use env vars and `.env.local`.

`CONTRIBUTING.md` flow: fork, feature branch, push, open a PR to `main` with "Allow edits from maintainers" checked, link the issue with a closing keyword (`fixes #XXX`) when possible; before requesting review all GitHub checks must be green and the branch up to date with `main`. Check existing issues/PRs first; issues are not assigned; of competing PRs the most succinct in-scope one is taken. Every PR to `main` gets an automatic Pipelock secret/agent-risk scan (`.github/workflows/pipelock.yml`). PRs explain problem, resulting behavior and validation, with screenshots for UI and migration notes (`AGENTS.md`).

**Pre-PR checklist** (`docs/llm-guides/development.md`; all required checks must pass before opening the PR):
1. `bin/rails test` (full Minitest suite, always)
2. `DISABLE_PARALLELIZATION=true bin/rails test:system` (when system tests apply; CI always runs them)
3. `bin/rubocop -f github -a`
4. `bundle exec erb_lint ./app/**/*.erb -a`
5. `npm run lint` (`npm run format:check` / `npm run format` for formatting)
6. `bin/brakeman --no-pager`
Inspect autocorrections before committing; record checks and failures accurately. Focused tests do not replace the full suite.

---

*Convention analysis: 2026-12-14*
