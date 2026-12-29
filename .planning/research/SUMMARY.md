# Project Research Summary

**Project:** Sure Bookkeeping Fork
**Domain:** Small-business bookkeeping (one set of books) in a Rails finance app, with one-way sync to QuickBooks
**Researched:** 2026-12-28
**Confidence:** MEDIUM

"From code reading, not run" marks findings taken from PR diffs or bodies. No tests, migrations or QuickBooks calls were run.

## Executive Summary

The fork turns Sure into a bookkeeping tool that feeds an accountant's QuickBooks. The work mostly exists already as 17 open, unmerged PRs. The milestone is to land them safely and close the gaps, not to build from scratch. The architecture in PRs #7, #9 and #11 (an outbox with claim before send, stored request, lookup before repeat, and a human review state) is sound: keep it and harden it. No new gems are needed; the only dependency change is the `css_parser` security upgrade to 3.9.0.

The approach: turn on the existing upstream CI, bring `upstream/main` in (287 commits behind), then merge one PR at a time on a green merged head. Ship the vendor payments (1099) report early, because 1099-NEC forms for 2026 payments are due **February 1, 2027**. Prove QuickBooks Online in a sandbox and a small production pilot before Desktop.

The main risk is a duplicate entry in QuickBooks. A repeated send that is refused can free a posting that QuickBooks may already hold (from code reading, not run). Fix this once in the shared `Outbox`: a possibly stored posting is parked for a person and never freed automatically. Anything that changes what gets posted (vendor, card payment type, do-not-send) must land before the first production send, because sent items are never edited.

## Key Findings

### Recommended Stack

Details: `STACK.md`.

- QuickBooks Online REST v3, `minorversion=75`, through the existing `HTTParty` provider class.
- QuickBooks Desktop through the Web Connector: hand-written SOAP on `nokogiri`, qbXML 13.0.
- `csv` and `rubyzip` for exports; reuse the CSV formula-injection escaping in `ReportsController`.
- Custom `LedgerChange` model (PR #13) for the audit trail; generic versioning gems miss the same bulk writes.
- Upstream GitHub Actions for CI. Actions shows 0 runs on the fork; `erb_lint` is missing from `ci.yml`.
- `css_parser` 3.9.0 fixes CVE-2026-152881. Upgrade; do not add an audit ignore.
- Limits: 500 requests/minute and 10/second per company; wait 60 seconds on 429; refresh tokens roll over 100 days with a 5-year cap.

### Expected Features

Details: `FEATURES.md`.

**Must have (table stakes):**
- Send-once core with mapping and review queue (#7)
- Do-not-send control and first-send preview (not seen in PR bodies, verify)
- Vendor sent as a QuickBooks vendor, not only in the memo (**missing**, from code reading)
- `CreditCardPayment` for bank-pays-card; PR #9 posts a journal entry (from code reading)
- Proof against real QuickBooks (not done in any PR)
- Reconciliation with sign-off, books check, closing date with history
- 1099 worksheet with year-correct threshold, and month-end balances export

**Should have (differentiators):**
- Send only through a chosen or closed date
- Open questions hold the send
- Sent-versus-books tie-out per account and month
- Books check as the close screen

**Defer (v2+):** receipt upload to QuickBooks, accountant packet, subscription audit polish.

**Do not build:** two-way sync, IIF/CSV as a second path into QuickBooks, automatic resend under a new id, general ledger, payroll, invoicing, 1099 filing or TIN storage.

**1099 rules** (IRS): general threshold $600 through 2025, $2,000 for 2026, $2,100 for 2027, indexed after. PR #15 applies $2,000 to every year from 2026 (from code reading), which is wrong from 2027.

### Architecture Approach

Details: `ARCHITECTURE.md`. QuickBooks is a destination, so it uses the `Syncable` scheduling machinery and no provider adapter. Outbound code reads ledger models and never writes them.

**Major components:**
1. `QuickbooksItem`, `Planner`, `ChartOfAccounts` - connection, what is ready and why, mapping
2. `Outbox` - the only owner of posting state
3. Online courier and Desktop web service - transport only; all state changes go through the Outbox
4. `LedgerChange` - history and after-close flag, fed by callbacks and explicit capture

### Critical Pitfalls

1. **Repeat send treated as first send** - flag `may_be_stored` in the Outbox; `reject!`, `discard!` and `release!` park instead. Test every exit path, first and repeat.
2. **Duplicate guards expire or can be edited away** (`requestid`, `DocNumber`, memo tag, 31-day lookup window) - look up first, repeat the same bytes and id, age-limit automatic repeats.
3. **Duplicates from outside retries** (bank feed "Add", overlapping history, re-import, edition switch, database restore, family data reset) - start-date and Match rules on the connect page; pause sending after restore; protect send history from reset.
4. **Stub-only proof** - record real sandbox responses; do not trust assumed error codes (600, 610, 2500, 6140).
5. **Self-reported PR results** - GitHub shows only `coord-integrity`; require full checks on the merged head.

## Where the Research Disagrees

| Topic | Positions | Use |
|-------|-----------|-----|
| When to merge #15 | ARCHITECTURE: late, with other reports (step 9). FEATURES, PITFALLS: early | **Early.** The IRS deadline is primary-source; #15 does not depend on QuickBooks. Keep ARCHITECTURE's "#17 before #15" |
| CI gate, upstream, #8 | PITFALLS: green `main` with #8 in the first phase, yet lists upstream catch-up before #8. ARCHITECTURE: checks, upstream, #8 | **Enable CI, sync upstream, merge #8, then make checks required.** `main` cannot be green on audit before #8 |
| #13 and #14 | PITFALLS: one integration step. ARCHITECTURE, FEATURES: one after the other | **One after the other**, #13 first (two sources, file-overlap data) |
| Do card payments count toward the 1099 threshold? | FEATURES: no; card and third-party network payments go on 1099-K (IRS, HIGH). PITFALLS: agrees, but did not match the text in the IRS page it fetched (MEDIUM). STACK: not researched | **Exclude them.** FEATURES is stronger; confirm the wording in the IRS PDF during planning. PR #15 excludes only `CreditCard` accounts, so debit card and payment-app payments still count (from code reading) |
| Posting a card payment | FEATURES: `CreditCardPayment`. PR #9 and the PITFALLS test list: journal entry | **`CreditCardPayment`** for Online; test bank-feed matching in the sandbox. Desktop type is open |
| `requestid` length | ARCHITECTURE, FEATURES: 36. STACK: 50 (third party, LOW). PITFALLS: says both | **Stay at 36 or less** |
| Automatic repeat limit | PRs: 3 days. PITFALLS: for example 24 hours. Retention of `requestid` is unconfirmed (STACK: at least 24 hours, LOW) | **24 hours** until the sandbox shows longer is safe |
| Extent of the freeing bug | PR #9 body: one path. ARCHITECTURE: four, across Online and Desktop. PITFALLS: also the closed-period rejection | **Treat all as suspect**; fix in the Outbox |
| Refresh token behavior | STACK: confirmed on Intuit's FAQ (HIGH). PITFALLS: cadence not confirmed | **STACK** (official page cited) |
| Desktop end of support | FEATURES: Desktop 2024 ends 2027-09-30. STACK: sources disagree, official page not fetched (LOW) | **Unconfirmed.** Check the accountant's year and edition |

## Implications for Roadmap

### Phase 1: Merge gate and upstream catch-up
**Rationale:** Every later merge depends on it.
**Delivers:** CI running (with ERB lint), upstream merged by merge commit, #8, checks required on `main`.
**Avoids:** Self-reported results, lost tables in `schema.rb`, fork drift.
**Notes:** Never hand-edit `schema.rb`. Start the Intuit production-key registration and sandbox testing now, on the branch.

### Phase 2: 1099 report and small fixes (deadline 2027-02-01)
**Rationale:** Only work with a hard date; independent of QuickBooks.
**Delivers:** #17 then #15, plus #16, #6, #12.
**Addresses:** Year-based threshold, vendor status and W-9 flag, payment-method override, visible no-merchant and similar-name totals. Label it a worksheet, not a filing.

### Phase 3: Audit trail, closing date, questions
**Rationale:** Most upstream overlap, touches the entry hot path, and history has no backfill, so it should be live before any send.
**Delivers:** #13 then #14; closing-date changes logged; history survives account delete or merge.
**Avoids:** Missed bulk writes (add a test that fails on a new unclassified `update_all`/`insert_all`/`delete_all`).

### Phase 4: Sync core
**Rationale:** Foundation for both connectors.
**Delivers:** #7 with never-free rule, a "not in QuickBooks, release it" action, reset protection, do-not-send, preview.

### Phase 5: QuickBooks Online and proof
**Rationale:** Online first; the sandbox is the largest unknown and may change the core.
**Delivers:** #9 with vendor `EntityRef`, `CreditCardPayment`, reconnect state; recorded sandbox responses; production pilot.
**Avoids:** Duplicates, stub-only proof, production-key surprises.

### Phase 6: Review checks, exports, close screen
**Rationale:** Books check can then show sync state.
**Delivers:** #2 (with sign-off), #5, #4, #1, and a read-only period comparison of sent items against QuickBooks.
**Notes:** #2, #4 and #1 do not depend on sync and can move earlier.

### Phase 7: QuickBooks Desktop
**Rationale:** Depends on #9 and needs a Windows PC with a real company file; audience is shrinking.
**Delivers:** #11 and proof over public HTTPS. Without a company file, keep it unmerged and do not claim it.

**Any time:** #10 (conflicts with `main`). **Ongoing:** weekly upstream merge. **Never:** merge #3 (held).

### Research Flags

Needs `--research-phase`:
- **Phase 2:** payee-type rules, IRS payment-method wording, state thresholds
- **Phase 4/5:** error codes per entity, `requestid` retention, production-key questionnaire, which calls are metered
- **Phase 7:** qbXML status codes, closing-date password behavior, unattended Web Connector, product support dates

Standard patterns, skip research: **Phase 1** (but re-check what upstream already updated), **Phases 3 and 6** (codebase work; read the unread PR diffs during planning).

## Confidence Assessment

| Area | Confidence | Notes |
|------|------------|-------|
| Stack | HIGH | Official pages and registry data; Web Connector MEDIUM, Desktop lifetime LOW |
| Features | MEDIUM | 1099 rules HIGH; QuickBooks behavior not run; gaps inferred from PR text and diffs |
| Architecture | MEDIUM | Codebase facts HIGH (from code reading, not run); Intuit behavior MEDIUM |
| Pitfalls | MEDIUM | Official limits HIGH; failure modes are inference until a test shows them |

**Overall confidence:** MEDIUM

### Gaps to Address

- Accountant's QuickBooks product and edition, bank feed on or off, and what is already booked there (payroll, invoices, payouts): sets Desktop priority and do-not-send defaults.
- Whether any install has run the PR migrations: decides retimestamping and in-place edits.
- Diffs of #2, #5, #14 and other non-sync PRs were mostly not read: review during phase planning.
- Whether QuickBooks reports closed-period and duplicate errors as assumed: confirm in sandbox.
- Do-not-send and preview may already exist in #7: verify before building.

## Sources

### Primary (HIGH confidence)
- https://www.irs.gov/instructions/i1099mec and https://www.irs.gov/pub/irs-pdf/i1099mec.pdf - thresholds, exclusions
- https://www.irs.gov/pub/irs-drop/rp-26-35.pdf - 2027 threshold
- https://developer.intuit.com/app/developer/qbo/docs/learn/limits-and-throttles - limits
- https://developer.intuit.com/app/developer/qbo/docs/develop/authentication-and-authorization/faq - tokens
- https://static.developer.intuit.com/output_html/qbo/docs/learn/learn-basic-field-definitions.html - `requestid`, `DocNumber`
- https://github.com/rubysec/ruby-advisory-db - `css_parser` patched versions
- Fork PRs, `upstream/main` comparison, repository code

### Secondary (MEDIUM confidence)
- Intuit help and blog pages; third-party Web Connector guide

### Tertiary (LOW confidence)
- Third-party pages on error codes, Desktop discontinuation and `requestid` retention - validate before relying on them

---
*Research completed: 2026-12-28*
*Ready for roadmap: yes*
