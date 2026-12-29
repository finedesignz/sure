# Sure Bookkeeping Fork

## What This Is

A fork of the open-source Sure personal-finance app (`we-promise/sure`, Rails) extended into a bookkeeping tool for a small business that keeps a single set of books. It keeps everything Sure already does (accounts, bank sync, imports, categorization, reports) and adds what is needed to close a period and hand clean books to an accountant: reconciliation and review checks, an audit trail with a closing date, 1099 and spend reports, exports, and one-way sync of transactions into QuickBooks Online and QuickBooks Desktop.

## Core Value

At the end of a period the books can be handed to an accountant with confidence: every transaction is accounted for, and each one reaches QuickBooks exactly once.

## Requirements

### Validated

<!-- Existing upstream capabilities, confirmed against routes and models in .planning/codebase/ARCHITECTURE.md (2026-12-14). -->

- ✓ Accounts of every type with balances, sparklines, balance sheet and account sharing -- existing
- ✓ Transactions with categories, tags, merchants, splits, attachments, transfers (with merge), bulk edit/delete, pending-duplicate merges and search filters -- existing
- ✓ Recurring transactions and bills, including an ICS bills feed -- existing
- ✓ Investments: trades, holdings, lots, securities, portfolio, cost basis -- existing
- ✓ Budgets, goals with pledges, plan hub, cash flow, reports and insights -- existing
- ✓ Rules engine with rule runs and Bayes/AI categorization -- existing
- ✓ Bank and broker sync through about 28 providers (Plaid, SimpleFIN, Mercury, Brex, Wise and others) -- existing
- ✓ Market data: exchange rates, security prices, property valuations through the provider registry -- existing
- ✓ Imports: CSV transactions/trades/accounts/categories/merchants/rules, QIF, Mint, YNAB, Monarch, Actual, PDF, Sure; account statements; family exports -- existing
- ✓ AI assistant with function tools, vector-store file search, usage tracking and an MCP endpoint -- existing
- ✓ REST API under `/api/v1` with API-key auth and OpenAPI docs -- existing
- ✓ Auth: passwords, MFA, passkeys, SSO (OIDC/SAML/Google/GitHub), invitations, impersonation, Stripe subscription -- existing
- ✓ Notifications: web push, APNs, insight notifications -- existing
- ✓ Clients: web (PWA), Flutter mobile, Tauri desktop -- existing
- ✓ Self-hosting: Docker/Helm, system health admin page, Sidekiq Web -- existing

### Active

<!-- Hypotheses until merged and used. Each item names the open fork PR that carries it (state on 2026-12-28: all 17 open, none merged). -->

QuickBooks
- [ ] Shared one-way, send-once sync core: account/category mapping, queue and review list, behind the preview toggle (PR #7)
- [ ] QuickBooks Online connection and posting, with no duplicate entry when a send is repeated (PR #9, stacked on #7; duplicate-on-refused-repeat must be fixed before merge)
- [ ] QuickBooks Desktop sync through the Web Connector (PR #11, stacked on #9)
- [ ] Sync proven against a real QuickBooks Online sandbox and a real QuickBooks Desktop company file (not done in any PR)

Books close, review and audit trail
- [ ] Statement reconciliation ties balance movement to the account's transactions (PR #2)
- [ ] Books check page counts what is left to settle in a period (PR #5)
- [ ] Change history and a books closing date that flags later edits (PR #13)
- [ ] Reimbursable expenses and open questions with CSV export; splits restored once on repeat import (PR #14)

Reporting, tax and spend
- [ ] Yearly vendor payments report for 1099 preparation (PR #15)
- [ ] Monthly balances and net worth export, CSV and XLSX (PR #4)
- [ ] Subscription audit for forgotten and doubled-up subscriptions (PR #1)

Import and data correctness
- [ ] Removed account shares drop out of cached net worth charts (PR #6)
- [ ] Bills with an unknown currency display instead of failing (PR #12)
- [ ] QIF reinvestment imports fixed; AI tests independent of the host (PR #16)
- [ ] Hungarian money rounding, comma-decimal display and hand-edited list URLs fixed (PR #17)

Security, tooling and upkeep
- [ ] Gems with published advisories updated; remaining `css_parser` advisory resolved or formally accepted (PR #8)
- [ ] Warn-only agent guard hooks for Claude Code sessions (PR #10, currently conflicting)
- [ ] Rails tests, lint and security checks run as required checks on fork PRs (today only `coord-integrity` runs on GitHub)
- [ ] Fork brought up to date with `upstream/main` and kept current

### Out of Scope

- Two-way QuickBooks sync, or editing items after they are sent -- owner decision 2026-12-25: one-way, sent items are never edited, only listed
- Multi-client or multi-entity books -- single set of books only (stated in PR #3)
- Merging the QuickBooks Desktop IIF export (PR #3) -- owner prefers sync to export; the PR is held open, not merged, closed or deleted
- Replacing QuickBooks or the accountant (general ledger, payroll, tax filing) -- Sure feeds the accountant's system, it does not become it
- Rewriting upstream architecture or stack -- the fork must stay mergeable with upstream

## Context

- Brownfield: a large, mature Rails app (544 migrations, 170 tables on 2026-12-14). Codebase map in `.planning/codebase/`. Repo conventions in `AGENTS.md` and `docs/llm-guides/` are binding (Minitest, DS components, `Current.family` tenancy, rswag for API docs).
- The fork is public on GitHub. Planning files must not hold private business detail or credentials.
- Fork position on 2026-12-28: `main` is 287 commits behind `upstream/main` and ahead only by planning/config commits. No feature PR has been merged yet.
- 17 PRs (#1-#17) were opened 2026-12-23 to 2026-12-25 by parallel cloud sessions. All are open; #7 -> #9 -> #11 are stacked; #10 conflicts with `main`; several bodies say "do not merge before #8".
- Many PRs touch the same files (`config/routes.rb` in ten of them, `db/schema.rb` in five, `entry.rb`/`transaction.rb` in #13 and #14), so merge order matters and each merge can conflict the rest. Five PRs add migrations (#7, #9, #11, #13, #14).
- Test results in the PR bodies were self-reported by the sessions that wrote them. GitHub shows only the `coord-integrity` check.
- Motivation stated in the PRs: books previously left an expense tracker as a QuickBooks import file; periods are sent to an accountant; 1099s need per-vendor totals.
- QuickBooks Online needs the member's own Intuit app client ID and secret plus OAuth tokens (sandbox by default). Desktop needs Intuit's Web Connector and a one-time password. PR #9 requires re-running `security:backfill_encryption` on installs that already ran it.

## Constraints

- **Tech stack**: Rails, Hotwire, Postgres, Sidekiq as upstream ships them; new dependencies need a strong reason -- `AGENTS.md`, and to stay mergeable with upstream
- **Compatibility**: fork changes must survive regular merges from `upstream/main` -- upstream moves fast (287 commits in two weeks)
- **Data safety**: QuickBooks sync is one-way and send-once; a duplicate ledger entry is a defect -- wrong books are worse than late books
- **Data safety**: migrations must not alter or drop existing data without explicit owner approval
- **Rollout**: new features ship behind the preview-feature gate (`docs/llm-guides/gating-a-preview-feature.md`); synced accounts are off by default and start on the connect day
- **Quality gate**: a PR merges only when CI and QC pass on its current head; a failed or missing QC is not a pass
- **Security**: no secrets in the repo; Intuit credentials are per-member and encrypted at rest
- **UI**: design-system tokens and `DS::*` components only; user-facing strings through `t()`

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| Define the fork as a small-business bookkeeping tool (2026-12-28) | Matches the 17 PRs already built; owner choice | -- Pending |
| QuickBooks sync over file export; both Online and Desktop; Online first (2026-12-24) | Owner preference; export leaves manual work | -- Pending |
| Sync is one-way and send-once; sent items are listed, never edited (2026-12-25) | Avoids two systems fighting over the same entry | -- Pending |
| Sync built as three stacked branches: core, Online, Desktop (2026-12-25) | Shared mapping and queue; each connector reviewable alone | -- Pending |
| Hold PR #3 (IIF export): do not merge, close or delete (2026-12-24) | Superseded by sync, kept as a reference | -- Pending |
| Merge a PR whenever QC passes, one at a time (2026-12-24) | Owner does not review PRs; avoids pile-up conflicts | -- Pending |
| First milestone = land the 17 open PRs and close their stated gaps (2026-12-28) | Work exists but is unmerged, untested against real QuickBooks, and overlapping | -- Pending |
| Planning files live on `main` in the public repo | Repo is not in the app list; planning is shared state for all sessions | -- Pending |

## Evolution

This document evolves at phase transitions and milestone boundaries.

**After each phase transition** (via `/gsd-transition`):
1. Requirements invalidated? -> Move to Out of Scope with reason
2. Requirements validated? -> Move to Validated with phase reference
3. New requirements emerged? -> Add to Active
4. Decisions to log? -> Add to Key Decisions
5. "What This Is" still accurate? -> Update if drifted

**After each milestone** (via `/gsd-complete-milestone`):
1. Full review of all sections
2. Core Value check -- still the right priority?
3. Audit Out of Scope -- reasons still valid?
4. Update Context with current state

---
*Last updated: 2026-12-28 after initialization*
