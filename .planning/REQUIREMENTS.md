# Requirements: Sure Bookkeeping Fork

**Defined:** 2026-12-28
**Core Value:** At the end of a period the books can be handed to an accountant with confidence: every transaction is accounted for, and each one reaches QuickBooks exactly once.

Most v1 requirements are carried by an open fork PR (named in brackets). A requirement is met only when its PR is merged on a green merged head and the stated gaps are closed. Items marked "verify first" may already exist in the PR; check the diff before building.

## v1 Requirements

### Merge Gate and Upkeep

- [ ] **GATE-01**: Every fork PR runs the Rails tests, Ruby lint, ERB lint, Biome and Brakeman on GitHub, and the result is visible on the PR
- [ ] **GATE-02**: `main` contains `upstream/main` (merged by merge commit, `schema.rb` never hand-edited) and the full check suite passes on it
- [ ] **GATE-03**: The dependency audit passes on `main`: gems with published advisories are updated, including `css_parser` to a patched release, with no audit ignore [PR #8]
- [ ] **GATE-04**: A PR cannot merge into `main` unless the required checks pass on its merged head
- [ ] **GATE-05**: Upstream is merged into `main` on a regular cadence with a documented procedure, so the fork stays within one week of upstream
- [ ] **GATE-06**: Claude Code sessions in the repo get warn-only agent guard hooks [PR #10, conflict with `main` resolved]

### Data Correctness

- [ ] **DATA-01**: User sees amounts in zero-decimal and comma-decimal currencies rounded and displayed correctly, and a hand-edited list URL shows a page instead of an error [PR #17]
- [ ] **DATA-02**: User can import QIF files with reinvestment and "X" actions without wrong or missing trades; AI tests pass regardless of host [PR #16]
- [ ] **DATA-03**: User no longer sees an account in net worth charts after its share is removed [PR #6]
- [ ] **DATA-04**: User sees a bill with an unknown currency listed instead of an error page [PR #12]

### 1099 and Vendor Reporting

- [ ] **TAX-01**: User can open a yearly vendor payments report that totals what was paid to each vendor in a calendar year [PR #15]
- [ ] **TAX-02**: The report applies the threshold for the selected tax year ($600 through 2025, $2,000 for 2026, $2,100 for 2027) and flags vendors at or over it
- [ ] **TAX-03**: Payments made by credit card, debit card or payment app are excluded from the 1099 total, and user can override the payment method on a payment when the account type gets it wrong
- [ ] **TAX-04**: User can see payments with no vendor and vendors with similar names, so totals split across spellings are not missed
- [ ] **TAX-05**: User can export the report to CSV, and the page labels it a preparation worksheet, not a filing

### Audit Trail and Close

- [ ] **AUDIT-01**: User can view a change history showing who changed which transaction, when, and what changed [PR #13]
- [ ] **AUDIT-02**: User can set a books closing date, and any later edit to a transaction dated on or before it is flagged in the history [PR #13]
- [ ] **AUDIT-03**: Changes to the closing date itself appear in the history
- [ ] **AUDIT-04**: History entries remain after the account or merchant they refer to is deleted or merged
- [ ] **AUDIT-05**: A test fails when new code bulk-writes ledger tables without recording or explicitly exempting the change
- [ ] **AUDIT-06**: User can mark an expense reimbursable, track it until repaid, and export the list to CSV [PR #14]
- [ ] **AUDIT-07**: User can attach an open question to a transaction and see all open questions in one list [PR #14]
- [ ] **AUDIT-08**: Re-importing a file does not double-count splits that were already restored [PR #14]

### QuickBooks Sync Core

- [ ] **SYNC-01**: Admin can turn on QuickBooks sync behind the preview toggle; every account is off by default and the start date is the connect day [PR #7]
- [ ] **SYNC-02**: Admin can map Sure accounts and categories to QuickBooks accounts, and nothing is sent for an unmapped item [PR #7]
- [ ] **SYNC-03**: User can see a review list of what is ready, sent, held and failed, with the reason for each [PR #7]
- [ ] **SYNC-04**: A posting that QuickBooks may already hold is never released for resending automatically; it is parked for a person on every exit path (refused repeat, timeout, closed period)
- [ ] **SYNC-05**: User can release a parked posting only after confirming it is not in QuickBooks
- [ ] **SYNC-06**: A family data reset, restore or move does not erase the record of what was sent, and sending pauses until a person confirms
- [ ] **SYNC-07**: User can exclude a transaction, category or account from sending (do-not-send) (verify first)
- [ ] **SYNC-08**: User can preview exactly what the first send will post before anything is sent (verify first)
- [ ] **SYNC-09**: The payee is sent as a QuickBooks vendor reference, not only as memo text

### QuickBooks Online

- [ ] **QBO-01**: Admin can connect a QuickBooks Online company with their own Intuit app credentials over OAuth, sandbox by default; credentials and tokens are encrypted at rest [PR #9]
- [ ] **QBO-02**: User sees a reconnect state when the connection expires or is revoked, and nothing is lost or sent twice across reconnect
- [ ] **QBO-03**: Expenses, deposits and transfers post to QuickBooks Online as the matching entity type, with a bank payment of a card posted as a credit card payment
- [ ] **QBO-04**: Repeating a send never creates a second entry: the same request id and payload are reused, a lookup runs before any repeat, and automatic repeats stop after 24 hours
- [ ] **QBO-05**: Sync respects Intuit rate limits and waits after a throttling response
- [ ] **QBO-06**: The send, repeat, closed-period and duplicate cases are proven against a real QuickBooks Online sandbox company, with the real responses recorded as test fixtures
- [ ] **QBO-07**: One real period is sent to a production QuickBooks Online company and tied out with zero duplicates

### Review Checks and Exports

- [ ] **REVIEW-01**: User can reconcile a statement and see whether the balance movement equals the account's transactions for the period [PR #2]
- [ ] **REVIEW-02**: User can sign off a reconciled statement period
- [ ] **REVIEW-03**: User can open a books check page that counts what is left to settle in a period (uncategorized, pending, foreign-currency, unconfirmed transfers) and drill into each count [PR #5]
- [ ] **REVIEW-04**: The books check shows QuickBooks sync state for the period (ready, held, parked, failed)
- [ ] **REVIEW-05**: User can compare, per account and month, what Sure sent against what QuickBooks holds
- [ ] **REVIEW-06**: User can export monthly balances and net worth to CSV and XLSX [PR #4]
- [ ] **REVIEW-07**: User can run a subscription audit that lists forgotten and doubled-up subscriptions [PR #1]

### QuickBooks Desktop

- [ ] **QBD-01**: Admin can connect QuickBooks Desktop through the Intuit Web Connector with a downloadable connection file and a one-time password [PR #11]
- [ ] **QBD-02**: Queued postings are delivered to QuickBooks Desktop when the Web Connector polls, with the same send-once and park rules as Online
- [ ] **QBD-03**: Desktop sync is proven with a real QuickBooks Desktop company file over public HTTPS before it is offered outside preview

## v2 Requirements

Deferred. Tracked but not in the current roadmap.

### Sync

- **SYNC-V2-01**: User can send only through a chosen or closed date
- **SYNC-V2-02**: An open question on a transaction holds it from sending
- **SYNC-V2-03**: Receipts attached in Sure upload to the matching QuickBooks entry

### Reporting

- **REPORT-V2-01**: User can produce an accountant packet for a period (reports, reconciliations, open items) in one download
- **REPORT-V2-02**: Subscription audit matches differently capitalised names and reports savings accurately
- **REPORT-V2-03**: 1099 worksheet covers state-level thresholds

### Audit

- **AUDIT-V2-01**: History covers merchant merge/delete, tags, notes and holdings, with a backfill for earlier changes
- **AUDIT-V2-02**: Edits on or before the closing date can be blocked, not only flagged

## Out of Scope

| Feature | Reason |
|---------|--------|
| Two-way QuickBooks sync, or editing sent items | Owner decision 2026-12-25: one-way, sent items are listed, never edited |
| QuickBooks IIF/CSV file export as a second path [PR #3] | Owner prefers sync; a second path invites duplicates; PR held open, not merged, closed or deleted |
| Automatic resend under a new request id | Defeats the send-once guarantee |
| Multi-client or multi-entity books | Single set of books only |
| General ledger, payroll, invoicing | The accountant's QuickBooks owns these |
| 1099 filing or TIN storage | Sure prepares a worksheet; filing and taxpayer IDs stay with the accountant |
| Rewriting upstream architecture or stack | The fork must stay mergeable with upstream |

## Traceability

Phase details are in `.planning/ROADMAP.md`.

| Requirement | Phase | Status |
|-------------|-------|--------|
| GATE-01 | Phase 1 | Pending |
| GATE-02 | Phase 1 | Pending |
| GATE-03 | Phase 2 | Pending |
| GATE-04 | Phase 2 | Pending |
| GATE-05 | Phase 1 | Pending |
| GATE-06 | Phase 2 | Pending |
| DATA-01 | Phase 3 | Pending |
| DATA-02 | Phase 4 | Pending |
| DATA-03 | Phase 4 | Pending |
| DATA-04 | Phase 4 | Pending |
| TAX-01 | Phase 3 | Pending |
| TAX-02 | Phase 3 | Pending |
| TAX-03 | Phase 3 | Pending |
| TAX-04 | Phase 3 | Pending |
| TAX-05 | Phase 3 | Pending |
| AUDIT-01 | Phase 5 | Pending |
| AUDIT-02 | Phase 5 | Pending |
| AUDIT-03 | Phase 5 | Pending |
| AUDIT-04 | Phase 5 | Pending |
| AUDIT-05 | Phase 5 | Pending |
| AUDIT-06 | Phase 6 | Pending |
| AUDIT-07 | Phase 6 | Pending |
| AUDIT-08 | Phase 6 | Pending |
| SYNC-01 | Phase 9 | Pending |
| SYNC-02 | Phase 9 | Pending |
| SYNC-03 | Phase 9 | Pending |
| SYNC-04 | Phase 9 | Pending |
| SYNC-05 | Phase 9 | Pending |
| SYNC-06 | Phase 9 | Pending |
| SYNC-07 | Phase 9 | Pending |
| SYNC-08 | Phase 9 | Pending |
| SYNC-09 | Phase 11 | Pending |
| QBO-01 | Phase 11 | Pending |
| QBO-02 | Phase 11 | Pending |
| QBO-03 | Phase 11 | Pending |
| QBO-04 | Phase 11 | Pending |
| QBO-05 | Phase 11 | Pending |
| QBO-06 | Phase 12 | Pending |
| QBO-07 | Phase 12 | Pending |
| REVIEW-01 | Phase 7 | Pending |
| REVIEW-02 | Phase 7 | Pending |
| REVIEW-03 | Phase 10 | Pending |
| REVIEW-04 | Phase 10 | Pending |
| REVIEW-05 | Phase 12 | Pending |
| REVIEW-06 | Phase 8 | Pending |
| REVIEW-07 | Phase 8 | Pending |
| QBD-01 | Phase 13 | Pending |
| QBD-02 | Phase 13 | Pending |
| QBD-03 | Phase 13 | Pending |

**Coverage:**
- v1 requirements: 49 total
- Mapped to phases: 49
- Unmapped: 0

---
*Requirements defined: 2026-12-28*
*Last updated: 2026-12-28 after roadmap creation*
