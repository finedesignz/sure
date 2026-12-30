# Testing Patterns

**Analysis Date:** 2026-12-14

## Test Framework

**Runner:**
- Rails Minitest (`gem "minitest", "~> 6.1"`, `minitest-mock`), parallelized across processors (`parallelize(workers: :number_of_processors)` in `test/test_helper.rb`; disable with `DISABLE_PARALLELIZATION=true`).
- Config: `test/test_helper.rb`; system tests `test/application_system_test_case.rb`.

**Assertion/mocking libraries:** Minitest assertions, Mocha (`mocha/minitest`), WebMock, VCR, `aasm/minitest`, `climate_control` (`with_env_overrides`), Capybara (system), SimpleCov (opt-in).

**RSpec exception:** `rspec-rails` + rswag used ONLY for OpenAPI documentation (`spec/`, `.rspec`, `spec/swagger_helper.rb`). Never write behavioral RSpec tests or factories.

**Run Commands:**
```bash
bin/rails test                                   # full suite (required before push)
bin/rails test test/models/account_test.rb:42    # one file / line
DISABLE_PARALLELIZATION=true bin/rails test:system   # system tests
COVERAGE=true bin/rails test                     # SimpleCov with branch coverage
bin/rails test:db                                # reset test DB (database-changing)
RAILS_ENV=test bundle exec rake rswag:specs:swaggerize   # regenerate docs/api/openapi.yaml
npm run lint                                     # biome lint for JS
```
Pre-PR checklist (`docs/llm-guides/development.md`, all required before opening the PR): 1) `bin/rails test`; 2) `DISABLE_PARALLELIZATION=true bin/rails test:system` when applicable; 3) `bin/rubocop -f github -a`; 4) `bundle exec erb_lint ./app/**/*.erb -a`; 5) `npm run lint` (`npm run format:check` for formatting); 6) `bin/brakeman --no-pager`. Also `bundle exec bundler-audit check --update` (CI) and, for API work, `RAILS_ENV=test bundle exec rspec` plus `ruby test/support/verify_api_endpoint_consistency.rb`. In a devcontainer, Selenium Chromium is included (`SELENIUM_REMOTE_URL`); `E2E_BROWSER=chrome` plus `http://localhost:7900` to watch (password in guide); keep headed runs serial.

## Test File Organization

**Location:** separate `test/` tree mirroring `app/`: `test/models`, `test/controllers` (incl. `test/controllers/api/v1`), `test/components` (`DS/`, `UI/`), `test/jobs`, `test/mailers`, `test/helpers`, `test/policies`, `test/services`, `test/lib`, `test/integration`, `test/system`, `test/channels`, `test/migrations`, `test/data_migrations`, `test/javascript` (`*_test.mjs`), `test/e2e/ai/`, `test/architecture`, `test/config`, `test/constraints`, `test/initializers`, `test/interfaces`, `test/middleware`, `test/shell` (shell script e2e), `test/views`, `test/workflows`, `test/vcr_cassettes`.

**Naming:** `*_test.rb`; class `<Subject>Test`.

**Architecture/guard tests:** `test/architecture/` (AI invariants such as `ai_capsule_only_test.rb`, `ai_gate_test.rb`), `test/api_endpoint_consistency_rule_test.rb`, `test/i18n_test.rb`, `test/encryption_verification_test.rb`, cop tests in `test/lib/rubocop/cop/sure/`.

## Test Structure

**Suite organization (model):**
```ruby
require "test_helper"

class BudgetCategoryTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @budget = budgets(:one)
  end

  test "descriptive sentence of behavior" do
    # arrange / act / assert
  end
end
```

**Controller/API pattern** (`test/controllers/api/v1/accounts_controller_test.rb`): `ActionDispatch::IntegrationTest`; `setup` builds `ApiKey.create!(user:, name:, scopes: [ "read" ], source: "web", display_key: "test_read_#{SecureRandom.hex(8)}")`; tests cover unauthenticated (`assert_response :unauthorized`, JSON `error`), missing scope, cross-family isolation, and happy path. Auth header is `X-Api-Key`.

**Web auth:** `sign_in(user)` helper in `test/test_helper.rb` posts to `sessions_path`.

**System tests** (`test/system/*_test.rb`): `ApplicationSystemTestCase`, `sign_in @user = users(:family_admin)`, Capybara finders/`assert_text`; use sparingly for critical flows; run non-parallel.

**Patterns:** `setup { }` for context; `test "sentence" do`; test names are plain sentences; create edge cases inline; unique names via `Time.now.to_f`/`SecureRandom.hex` to avoid collisions.

## Mocking

**Framework:** Mocha.

```ruby
Family.any_instance.stubs(:get_link_token).returns("test-link-token")
CustomEventProcessor.expects(:process_result).with(4).once
```

**Guidance (`docs/llm-guides/testing.md`):**
- Set expectations before calling the subject, then assert the returned result.
- Prefer `OpenStruct` (or a tiny mock class) for mock instances; mock only what the test needs; do not stub irrelevant return values.
- Respect class boundaries: assert outputs and that commands receive correct arguments, not another class's internals.
- Do not test ActiveRecord persistence itself or duplicate another class's tests.

**External HTTP:** VCR with `hook_into :webmock`, cassettes in `test/vcr_cassettes/`, `record: :none` (missing cassette fails, never records live), `erb: true`. Secrets scrubbed via `filter_sensitive_data` (`<OPENAI_ACCESS_TOKEN>`, `<STRIPE_SECRET_KEY>`, `<PLAID_SECRET>`, ...) in `test/test_helper.rb`. CI also runs `script/ci/deny_provider_http.rb` to forbid live provider HTTP. Plaid forced to sandbox with dummy ids.

**Env overrides:** `with_env_overrides(KEY: "v") { ... }` (ClimateControl) instead of mutating `ENV`.

## Fixtures and Factories

No factories. YAML fixtures in `test/fixtures/*.yml`, loaded globally (`fixtures :all`). Keep small: ~2-3 per model for base cases (`families(:dylan_family)`, `users(:family_admin)`, `budgets(:one)`); ERB allowed (`<%= 90.days.ago %>`).

Shared helpers in `test/support/` (required from `test/test_helper.rb`): `entries_test_helper.rb` (`EntriesTestHelper`), `sql_query_capture.rb`, `ledger_testing_helper.rb`, `balance_test_helper.rb`, `securities_test_helper.rb`, `provider_test_helper.rb`, `provider_item_lifecycle_tests.rb`, `provider_adapter_test_interface.rb`, `family_lock_test_helper.rb`, `rake_task_test_helper.rb`, `ai_test_helper.rb`, `ai_e2e_helper.rb`, and others (`financekit_test_helper.rb`, `onchain_test_helper.rb`, `web_push_test_helper.rb`, `provider_items_controller_tests.rb`, `portfolio_*_test_helper.rb`, `verify_api_endpoint_consistency.rb`; 31 files in `test/support/`). Reuse these for large data sets and provider lifecycle contract tests.

**Global per-test setup:** `Setting.clear_cache` (rails-settings-cached leaks across transactions) and `Ai::Sequencer.forget_gates`.

## Coverage

**Requirements:** None enforced. SimpleCov (branch coverage) activates with `COVERAGE=true`, with per-worker command names for parallel runs.

## Test Types

**Unit:** models, POROs, components (`test/components/DS`), jobs, helpers - majority of tests.

**Integration:** controller/API tests with `ActionDispatch::IntegrationTest`; rswag specs in `spec/requests/api/v1/` are documentation only (no behavioral assertions; shared `X-Api-Key` pattern, `swagger_helper`).

**System:** Capybara-driven `test/system/`, sharded out from unit CI.

**JS:** Node-run `test/javascript/*_test.mjs` for pure helpers (`parse_amount_paste`, `evaluate_amount_expression`).

**Live AI e2e:** `test/e2e/ai/`, skipped unless `AI_E2E=1`, run on release tags (`ai-e2e.yml`, `llm-evals.yml`), not in the PR suite; recorded evals run on PRs (`ai-evals.yml`) and live evals only with the `ai-live` PR label (`ai-live.yml`); see `docs/llm-guides/ai-pipeline.md`.

## CI (`.github/workflows/ci.yml`, called from `pr.yml`)

`pr.yml` ("Pull Request"; on `pull_request` opened/synchronize/reopened and `workflow_dispatch`, skips changes only under `charts/**`, `mobile/**`, `desktop/**`, cancels superseded runs) has one job `ci` that calls `ci.yml`. `publish.yml` also calls `ci.yml` before building the Docker image. Jobs in `ci.yml` ("CI", `workflow_call` with input `require_js_dependency_audit`):

| Job | Runs |
|-----|------|
| `scan_ruby` | `bin/brakeman --no-pager`; `bundle exec bundler-audit check --update` |
| `scan_js` | `bin/importmap audit` (1 attempt, `continue-on-error` unless `require_js_dependency_audit`; then 3 attempts with backoff) |
| `lint` | `bin/rubocop -f github` |
| `lint_js` | Node 24, `npm install`, `npm run lint` |
| `test_unit_shard` (shown as `test_unit (n/2)`, shards 1-2) | Postgres 18 + Redis services; `ruby script/ci/deny_provider_http.rb`; `db:create`, `db:schema:load`, `db:seed`; `bin/rails test:prepare`; `bin/rails test` on its share of every `test/**/*_test.rb` except `test/system`, `test/dummy`, `test/fixtures`; shard 1 also reruns files containing `encryption_ready?` with throwaway `ACTIVE_RECORD_ENCRYPTION_*` keys ("Encryption tests") |
| `test_unit` | aggregate check, requires `test_unit_shard` success |
| `test_api_docs` | `db:create`, `db:schema:load`, then `bundle exec rspec` (rswag specs) |
| `test_system_shard` (shown as `test_system (n/3)`, shards 1-3) | Chrome install; deny_provider_http guard; DB setup + seed; `bin/rails test:prepare`; `DISABLE_PARALLELIZATION=true bin/rails test` on `test/system` shard files; uploads `tmp/screenshots` on failure |
| `test_system` | aggregate check over `test_system_shard` |

`erb_lint` and `npm run format:check` are in the local pre-PR checklist but not in `ci.yml`. Other workflows (all 22 in `.github/workflows/`):
- PR/main gates: `mobile-ci` (`flutter-build.yml`: `flutter analyze`, `flutter test`), `chart-ci` (`helm-checks`: `helm lint`, `helm template`), `backup-e2e` (`backup_e2e`: shellcheck, compose validity, `test/shell/sure_backup_e2e.sh`), `pipelock` (`security-scan`), `ai-evals` (`recorded_evals`: `rake evals:ci_regression`).
- Opt-in: `ai-live` (`live`, only with PR label `ai-live`: `bin/rails test test/models/ai/live` plus live evals).
- Tag `v*` or dispatch: `ai-e2e` (`e2e`: `bin/rails test test/e2e/ai`; `live`), `llm-evals` (`check_openai`, `discover_datasets`, `run_evals`, `summarize_evals`, `skip_evals`), `llm-pricing` (`refresh`), `ios-testflight`, `mobile-release`, `mobile-build`, `chart-release`.
- Release/deploy: `publish` (`prepare`, `ci`, `build`, `merge`, `deploy_demo`, `deploy_app`, `helm`, `mobile`, `desktop`, `release`), `helm-publish`, `desktop-release`, `google-play-upload`, `flutter-build`.
- Housekeeping: `sync-maybe-sure` (mirror sync, `we-promise/maybe-sure` only), `update-docs`.

## Common Patterns

**Auth failure test:**
```ruby
get "/api/v1/accounts"
assert_response :unauthorized
assert_equal "unauthorized", JSON.parse(response.body)["error"]
```

**Job testing:** `include ActiveJob::TestHelper`; define inner job classes inside the test class (`test/architecture/ai_capsule_only_test.rb`).

**Rule for new API endpoints:** add Minitest coverage first, then rswag doc spec, then regenerate OpenAPI (`docs/llm-guides/api-endpoint-consistency.md`).

---

*Testing analysis: 2026-12-14*
