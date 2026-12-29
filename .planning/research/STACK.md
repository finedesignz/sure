# Stack Research

**Domain:** Bookkeeping features added to an existing Rails personal-finance app (QuickBooks Online and Desktop one-way sync, books close and audit trail, 1099 reporting, exports, CI)
**Researched:** 2026-12-28
**Confidence:** HIGH for the QuickBooks Online REST facts, gem versions and CI state; MEDIUM for the Web Connector protocol; LOW for QuickBooks Desktop product lifetime

## Summary

- **No new gems.** Everything needed is already in the Gemfile. The open feature branches already follow this (their diff against `main` changes no `Gemfile` or `Gemfile.lock` line). Keep it that way.
- **`css_parser` now has a fixed release.** 3.7.0 (2026-12-25) patches CVE-2026-152881; 3.9.0 (2026-12-27) is current. PR #8 predates it. Upgrade; do not add an audit ignore.
- **CI already exists upstream but has never run on the fork** (0 workflow runs). Turn it on; do not write a new pipeline. `erb_lint` is not part of it and must be added.

## Recommended Stack

### Core Technologies

| Technology | Version | Purpose | Why | Confidence |
|------------|---------|---------|-----|------------|
| QuickBooks Online Accounting API v3 (REST, JSON) | `minorversion=75` | Online sync | 75 is the default; values below 75 are ignored since 2025-08-01 | HIGH |
| `HTTParty` (in Gemfile) through `Provider::QuickbooksOnline` | existing | HTTP and OAuth2 client | A few endpoints only; matches the repo provider pattern and SSL config. Already written on the sync branch | HIGH |
| `nokogiri` (in lockfile) | 1.19.7 | qbXML build/parse, SOAP envelope, `.qwc` file | The Web Connector needs 8 SOAP operations; a small hand-written handler is enough | HIGH |
| qbXML | pin `13.0` | Desktop request format | What the branch writes; it refuses older QuickBooks. Raise only if a needed element requires it | MEDIUM |
| `csv` (in Gemfile) | 3.3.5 | CSV exports | Already used by reports and family export | HIGH |
| `rubyzip` (in Gemfile) | `~> 3.4` | XLSX writing (PR #4) | A flat single-sheet workbook is a handful of XML files in a zip | HIGH |
| Custom `LedgerChange` model (PR #13) | n/a | Audit trail and closing date | Needs closing-date semantics and explicit capture for bulk writes; a generic versioning gem gives neither for free | MEDIUM |
| GitHub Actions `pr.yml` -> `ci.yml` (upstream files) | existing | CI | Staying identical to upstream keeps merges clean | HIGH |

## (a) QuickBooks Online

### OAuth2

| Rule | Value | Confidence |
|------|-------|------------|
| Authorize URL | `https://appcenter.intuit.com/connect/oauth2`, scope `com.intuit.quickbooks.accounting`, `state` required | HIGH |
| Redirect URI | HTTPS, no IP addresses, no query parameters | HIGH |
| Access token | 3600 seconds | HIGH |
| Refresh token | 100 days, rolling; value changes about every 24 hours and the old one expires | HIGH |
| Hard cap | 5 years, then the member must reconnect | HIGH |
| Concurrency | Two refreshes with the same token: the second gets `invalid_grant`, and repeated attempts may invalidate the token | HIGH |

Prescriptions:

1. Refresh under a row lock and commit the new refresh token before using the access token (the branch does this).
2. Store `x_refresh_token_expires_in` from the token response and warn before expiry. The branch `token_request` keeps only `access_token`, `refresh_token`, `expires_in`. (Field: MEDIUM, seen in an Intuit sample response through search only.)
3. Do not delete credentials on `invalid_grant`. Intuit says a service outage can also return it. Mark "reconnect needed" and keep the queue.
4. A connection that sends nothing for 100 days lapses. Show a reconnect state; do not add a keep-alive job unless that proves to be a real problem.

### Endpoints

Base URLs: `https://sandbox-quickbooks.api.intuit.com` and `https://quickbooks.api.intuit.com`, path `/v3/company/{realmId}/...` (as coded on the branch). Query responses hold at most 1000 entities, so page them (HIGH). Log the `intuit_tid` response header (HIGH).

### Idempotency (`requestid`)

| Fact | Confidence |
|------|------------|
| `requestid` is a query parameter; a repeated value returns the first response instead of creating a second record | MEDIUM (third-party reproduction of Intuit guidance) |
| Length limit 50 characters; retained at least 24 hours | LOW (third-party only, not confirmed in Intuit docs) |

Prescriptions:

- Persist `request_id` and the exact request body before the first send; repeat with both unchanged.
- Treat `requestid` as a short-term guard only. Look the record up before repeating (the branch does).
- A validation fault on a **repeat** does not prove the first attempt stored nothing. `QuickbooksItem::OnlineCourier#create` currently rejects the posting on any non-"already sent" validation code, including on the repeat path. This must be fixed before PR #9 merges.
- The branch treats codes 600 and 6140 as "already sent". Confirm both against a real sandbox; not verified here.

### Rate limits (official page, HIGH)

| Limit | Value |
|-------|-------|
| Per realm | 500 requests/minute |
| Per realm and app | 10 requests/second |
| Batch | max 30 payloads; 40 batch requests/minute per realm and app; 120 per realm |
| On 429 | wait 60 seconds |
| Request timeout | 45 seconds |
| Partner Program, Builder tier | 500,000 CorePlus calls per workspace per month, then 429 |

One posting at a time from Sidekiq fits well inside these. Do not use the batch endpoint: per-item `requestid` and error handling are simpler and safer for send-once. Which calls count as CorePlus was not verified; keep lookups narrow.

### Sandbox

Sandbox is the default in the branch and uses development keys; production uses separate keys (HIGH). Sandbox has its own base URL and the same per-realm limits. **Not verified:** what Intuit currently requires to issue production keys to a member's private app (app assessment, hosted legal URLs). Research this before promising production use.

## (b) QuickBooks Desktop (Web Connector)

The Web Connector (Windows, next to QuickBooks) calls a SOAP service that Sure hosts. Sure never calls QuickBooks. It runs only while that Windows user is logged in and the company file can be opened, so design for delays of hours.

| Operation (namespace `http://developer.intuit.com/`) | Return |
|------------------------------------------------------|--------|
| `serverVersion`, `clientVersion` | string; empty client answer accepts any version |
| `authenticate` | `[ticket, ""]` use open company file, or `none`, `nvu`, `busy` in slot 2 |
| `sendRequestXML` | qbXML, or `""` when nothing to send |
| `receiveResponseXML` | percent done; 100 finishes; negative triggers `getLastError` |
| `connectionError` | `done` to stop |
| `getLastError`, `closeConnection` | message string |

The branch implements all eight (confidence MEDIUM: protocol checked against a third-party implementation written from Intuit's guide, not against the guide itself). One source says Intuit's reference names the version call `getServerVersion`; confirm during the live test.

`.qwc` file: `AppName` (unique), `AppID`, `AppURL`, `AppDescription`, `AppSupport`, `UserName`, `OwnerID` (fixed per application), `FileID` (per connection), `QBType` `QBFS`, `Scheduler/RunEveryNMinutes`. `AppURL` must be HTTPS except `localhost`. The password is never in the file. Self-hosted installs need a publicly trusted certificate for real use (MEDIUM).

qbXML rules: element order is fixed by schema; write at or below the version the Web Connector reports; check `statusCode` on every response (`0` success, `3140` bad reference). Set `newMessageSetID` / `oldMessageSetID` for message-set error recovery (the branch does); this is Desktop's counterpart to `requestid`.

XML safety: keep the branch `SafeXml` parser (rejects DOCTYPE, `nonet`). The endpoint is unauthenticated until `authenticate`, so keep the `rack-attack` rule.

**Product lifetime (LOW):** third-party sources say Pro/Premier Plus stopped selling to new customers in 2024, Desktop 2023 lost connected services on 2026-05-31, Enterprise continues, and they disagree on whether Desktop 2024 loses support on 2027-09-30. Intuit's official policy page could not be fetched (HTTP 500 from the scraper). Check the member's Desktop year and edition before the Desktop phase. This supports the Online-first order.

## (c) XLSX and CSV export

- CSV: stdlib-style `CSV.generate(force_quotes: true)`. Reuse the formula-injection escaping in `ReportsController` (CWE-1236) for every user-supplied text cell. Accountant exports, 1099 and vendor reports must not skip it.
- XLSX: keep the `rubyzip` writer from PR #4. If a second XLSX export appears (1099, vendor payments), extract that writer into a shared class. Do not copy it.
- Add `caxlsx` (4.5.0) only if multi-sheet, formulas or rich formatting become real requirements.
- `ReportsController` contains unused code that requires `caxlsx`, which is not installed. It is upstream code; leave it, and do not enable it without the gem.

## (d) Audit trail

Keep the hand-built append-only `LedgerChange` (PR #13).

- Its one weakness: model callbacks miss `update_all`, `insert_all`, `delete_all` and `import!`. PR #13 has `capture_entries` for that. Every upstream merge can add a new bulk write, so add a review step or a test that flags new bulk writes to `entries`/`transactions`.
- `paper_trail` (17.1.0) and `audited` (5.8.0) are callback-based, so they share the same gap and add a dependency plus a generic table.
- `logidze` (1.4.2) captures bulk writes through database triggers, but installs triggers and columns on upstream tables, which raises merge and data-safety cost. Reconsider only if complete capture becomes a hard requirement.

## (e) CI

### Current state (verified 2026-12-28)

- Actions is enabled in repo settings and workflows show "active", but `actions/runs` returns `total_count: 0`. Likely cause: the per-fork enable button in the Actions tab was never used (MEDIUM, inferred).
- PRs show only `coord-integrity`. `main` has no branch protection.
- `ci.yml` already runs: Brakeman, `bundler-audit check --update`, importmap audit, RuboCop, Biome (`npm run lint`), unit test shards, rswag specs, system test shards.
- `erb_lint` is not in `ci.yml` (grep of job and command names), although `AGENTS.md` requires it before a PR.

### Prescriptions

1. Enable Actions, then prove it with a `workflow_dispatch` run of `pr.yml`.
2. Disable on the fork, in settings rather than by editing files: `sync-maybe-sure` (scheduled), publish, release and mobile store workflows that need upstream secrets.
3. Add ERB lint. Prefer a separate fork-only workflow file so `ci.yml` stays identical to upstream. PR #8 reports `erb_lint` with `globstar` fails on five prompt files on `main`; scope the command to the templates it passes on or exclude those five in config.
4. After one green run, require the checks on `main` (`lint`, `lint_js`, `scan_ruby`, `test_unit`, `test_api_docs`, `test_system`).

### bundler-audit and `css_parser`

```bash
bundle update css_parser --conservative   # 3.3.0 -> 3.9.0
bundle exec bundler-audit check --update
```

- `lookbook` 2.3.11 declares `css_parser >= 0`, so nothing else has to move. 3.9.0 needs Ruby >= 3.3.
- ruby-advisory-db lists `patched_versions: >= 3.7.0` for CVE-2026-152881 (GHSA-6ggc-xqfj-9wpf). 3.7.0 and 3.9.0 also fix further `css_parser` advisories per its changelog, so take 3.9.0.
- An OSV batch query of the PR #8 lockfile reported nothing for this advisory. Keep `bundler-audit` as the gate; do not replace it with OSV alone.

If a future advisory really has no fixed release, add `.bundler-audit.yml` at the repo root:

```yaml
---
ignore:
  - CVE-YYYY-XXXXX # why it is unreachable here; recheck date
```

One ID per line with a written reason, never `continue-on-error` on the audit job. `bundler-audit` has no expiry setting, so the recheck date is a manual duty. (HIGH)

## Installation

```bash
# No new dependencies. Only the security bump:
bundle update css_parser --conservative
```

## Alternatives Considered

| Recommended | Alternative | When to Use Alternative |
|-------------|-------------|-------------------------|
| HTTParty provider class | `quickbooks-ruby` 2.0.7 (last release 2025-04-14) | If many more entities with full object mapping are needed |
| Hand-written SOAP handler | `qbwc` 2.0.0 (2026-04-01) | If starting from zero; not after the branch already has its own queue and sessions |
| `rubyzip` writer | `caxlsx` 4.5.0 | Multi-sheet, styled or formula workbooks |
| Custom `LedgerChange` | `logidze` 1.4.2 | If database-level capture is mandatory |
| Upstream GitHub Actions | Separate external CI | Only if hosted runners become unusable |

## What NOT to Use

| Avoid | Why | Use Instead |
|-------|-----|-------------|
| `intuit-oauth`, direct `oauth2` wrapper for Intuit | Extra layer over two POST calls already written; rotation and locking stay ours | `Provider::QuickbooksOnline` |
| `qbwc` engine now | Second queue and session store beside the outbox, without the app's family scoping | Existing `Desktop::WebService` |
| `wash_out` (last release 2017) | Unmaintained SOAP framework | Nokogiri handler |
| `minorversion` below 75 | Ignored by Intuit | 75 |
| QuickBooks Batch endpoint | Partial failures complicate send-once | One create per `requestid` |
| `paper_trail`, `audited` | Same bulk-write gap, more dependency | `LedgerChange` |
| Audit ignore for `css_parser` | A patched release exists | Upgrade to 3.9.0 |
| Editing upstream `ci.yml` heavily | Merge conflicts with a fast-moving upstream | Settings toggles and fork-only workflow files |

## Version Compatibility

| Package | Compatible With | Notes |
|---------|-----------------|-------|
| `css_parser` 3.9.0 | `lookbook` 2.3.11, Ruby 3.4.13 | Unconstrained by lookbook; run tests after the bump |
| `rubyzip` (PR #8 moves to 3.9.0) | PR #4 XLSX writer | Uses `Zip::OutputStream.write_buffer`; run PR #4 tests after PR #8 lands |
| qbXML 13.0 | Recent QuickBooks Desktop | Exact minimum QuickBooks year not verified |

## Open Items (need phase-specific research)

- Production-key requirements for a member's own Intuit app.
- Official `requestid` length and retention; meaning of codes 600 and 6140.
- Which API calls are CorePlus.
- QuickBooks Desktop support dates, from Intuit's policy page.
- Real sandbox and real company-file proof (not done in any PR).
- 1099 rules (thresholds, payment-method exclusions) were outside this stack question and were not researched.

## Sources

- https://developer.intuit.com/app/developer/qbo/docs/learn/explore-the-quickbooks-online-api/minor-versions -- minor version 75 (official)
- https://developer.intuit.com/app/developer/qbo/docs/learn/limits-and-throttles -- limits, batch, Builder tier (official)
- https://developer.intuit.com/app/developer/qbo/docs/develop/authentication-and-authorization/faq -- token lifetimes, rotation, redirect URI, invalid_grant (official)
- https://developer.intuit.com/app/developer/qbo/docs/learn/rest-api-features -- URI formats, headers (official)
- https://reflektlab.ai/blog/quickbooks-web-connector-qbxml -- Web Connector callbacks and `.qwc` (third-party, MEDIUM)
- https://www.codeproject.com/Articles/1083765/Idempotent-Quickbooks-Online-integrations-Reques -- `requestid` behavior (third-party, via search)
- https://developers.apideck.com/apis/accounting/quickbooks/gotchas -- `requestid` limits (third-party, via search, LOW)
- https://rubygems.org/api/v1/gems/{name}.json -- gem versions and dates, 2026-12-28
- https://github.com/rubysec/ruby-advisory-db/blob/master/gems/css_parser/CVE-2026-152881.yml -- patched versions
- https://github.com/premailer/css_parser/blob/master/CHANGELOG.md -- 3.7.0 to 3.9.0 fixes
- https://github.com/rubysec/bundler-audit#readme -- ignore configuration
- GitHub API for `finedesignz/sure`, and the fork branches `claude/quickbooks-desktop`, `claude/project-thread-tnwvz1`, `claude/project-thread-ohbhv6`, `claude/gem-security-updates`

---
*Stack research for: bookkeeping features in a Rails finance app*
*Researched: 2026-12-28*
