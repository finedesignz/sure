# Roadmap: Sure Bookkeeping Fork

## Overview

The first milestone lands the open fork PRs safely and closes their stated gaps. It starts with a merge gate (checks visible, upstream merged, `main` protected), then ships the 1099 worksheet ahead of its 2027-02-01 filing date, then data fixes, the audit trail and the review checks that do not need sync. QuickBooks comes last and in order: sync core, Online, proof against real Online, then Desktop.

## Standing Rules (all phases)

- A PR is merged one at a time, only on a green merged head. A requirement is met only when its PR is merged and its stated gaps are closed. A phase that carries a PR reads its diff during planning.
- Order: #17 before #15. #13 before #14, one after the other. #7 before #9 before #11.
- The audit trail (Phase 5) is live before any QuickBooks send.
- Anything that changes what gets posted (vendor reference, card payment type, do-not-send) lands before the first production send.
- PR #3 (IIF export) is held: never merged, closed or deleted.
- `db/schema.rb` is never hand-edited. Migrations do not alter or drop existing data without explicit owner approval.
- New user-facing features ship behind the preview-feature gate.

## Phases

**Phase Numbering:**
- Integer phases (1, 2, 3): Planned milestone work
- Decimal phases (2.1, 2.2): Urgent insertions (marked with INSERTED)

- [ ] **Phase 1: Checks Visible and Upstream Caught Up** - Full checks run on every PR, `main` contains upstream, and upstream merges have a cadence
- [ ] **Phase 2: Gated and Audit-Clean Main** - Dependency audit passes, required checks block bad merges, agent guard hooks in place (PRs #8, #10)
- [ ] **Phase 3: 1099 Vendor Worksheet** - Correct amounts and a yearly vendor payments report with CSV export (PRs #17, #15)
- [ ] **Phase 4: Import and Display Fixes** - QIF imports, removed shares and unknown currencies behave correctly (PRs #16, #6, #12)
- [ ] **Phase 5: Change History and Closing Date** - Who changed what, with edits after the close flagged (PR #13)
- [ ] **Phase 6: Reimbursables and Open Questions** - Track money owed back and unanswered questions (PR #14)
- [ ] **Phase 7: Statement Reconciliation and Sign-Off** - Tie a statement to its transactions and sign the period off (PR #2)
- [ ] **Phase 8: Period Exports and Subscription Audit** - Monthly balances export and forgotten-subscription list (PRs #4, #1)
- [ ] **Phase 9: QuickBooks Sync Core** - Map, preview, review and park, with no connector able to send twice (PR #7)
- [ ] **Phase 10: Books Check** - One page showing what is left to settle in a period, including sync state (PR #5)
- [ ] **Phase 11: QuickBooks Online Posting** - Connect a company and post each transaction once (PR #9)
- [ ] **Phase 12: QuickBooks Online Proof and Tie-Out** - Sandbox and production proof, with a sent-versus-held comparison
- [ ] **Phase 13: QuickBooks Desktop** - Deliver the same postings through the Web Connector (PR #11)

## Phase Details

### Phase 1: Checks Visible and Upstream Caught Up
**Goal:** Every fork PR shows real check results, and `main` is current with upstream
**Mode:** mvp
**Depends on**: Nothing (first phase)
**Requirements**: GATE-01, GATE-02, GATE-05
**Success Criteria** (what must be TRUE):
  1. Any fork PR shows the results of the Rails tests, Ruby lint, ERB lint, Biome and Brakeman on GitHub
  2. `main` contains `upstream/main` through a merge commit, with `db/schema.rb` not hand-edited
  3. The five checks above pass on `main` after the upstream merge (the dependency audit is closed in Phase 2)
  4. A documented upstream-merge procedure with a set cadence exists, and following it keeps the fork within one week of upstream
**Notes:** Order is enable CI, then merge upstream. `erb_lint` is missing from `ci.yml`, and Actions has no runs on the fork yet. GATE-05 is ongoing for the whole milestone; this phase establishes it. Re-check what upstream already updated before Phase 2.
**Plans**: TBD

### Phase 2: Gated and Audit-Clean Main
**Goal:** `main` is fully green and nothing reaches it without passing the checks
**Mode:** mvp
**Depends on**: Phase 1
**Requirements**: GATE-03, GATE-04, GATE-06
**Success Criteria** (what must be TRUE):
  1. The dependency audit passes on `main`, with `css_parser` and other advised gems on patched releases and no audit ignore (PR #8)
  2. A PR whose required checks fail or are missing on its merged head cannot be merged into `main`
  3. A Claude Code session in the repo that trips a guard sees a warning and is not blocked (PR #10, conflict with `main` resolved)
**Notes:** Merge #8 before making the checks required.
**Plans**: TBD

### Phase 3: 1099 Vendor Worksheet
**Goal:** User can prepare 2026 vendor totals for 1099 work before 2027-02-01
**Mode:** mvp
**Depends on**: Phase 2
**Requirements**: DATA-01, TAX-01, TAX-02, TAX-03, TAX-04, TAX-05
**Success Criteria** (what must be TRUE):
  1. Zero-decimal and comma-decimal currency amounts display correctly rounded, and a hand-edited list URL shows a page instead of an error (PR #17, merged first)
  2. User can open a vendor payments report for a calendar year, with each vendor flagged at or over that year's threshold ($600 through 2025, $2,000 for 2026, $2,100 for 2027) (PR #15)
  3. Credit card, debit card and payment app payments are left out of the totals, and user can override the payment method on any payment
  4. User can see payments with no vendor and vendors with similar names
  5. User can export the report to CSV, and the page calls it a preparation worksheet, not a filing
**Research:** Needs phase research: payee-type rules and the IRS wording on excluded payment methods. State-level thresholds are v2.
**Notes:** From code reading, PR #15 applies $2,000 to every year from 2026 and excludes only credit card accounts. Both are gaps to close.
**Plans**: TBD
**UI hint**: yes

### Phase 4: Import and Display Fixes
**Goal:** Imported and shared data shows up correctly, with no wrong trades or error pages
**Mode:** mvp
**Depends on**: Phase 2
**Requirements**: DATA-02, DATA-03, DATA-04
**Success Criteria** (what must be TRUE):
  1. User can import a QIF file with reinvestment and "X" actions and get the correct trades, none missing (PR #16)
  2. The AI tests pass regardless of which host runs them (PR #16)
  3. After an account share is removed, that account no longer appears in the user's net worth charts (PR #6)
  4. A bill with an unknown currency is listed instead of producing an error page (PR #12)
**Plans**: TBD
**UI hint**: yes

### Phase 5: Change History and Closing Date
**Goal:** User can see every change to the books and spot edits made after they were closed
**Mode:** mvp
**Depends on**: Phase 2
**Requirements**: AUDIT-01, AUDIT-02, AUDIT-03, AUDIT-04, AUDIT-05
**Success Criteria** (what must be TRUE):
  1. User can view who changed which transaction, when, and what changed (PR #13)
  2. User can set a books closing date, and a later edit to a transaction dated on or before it is flagged in the history
  3. Changes to the closing date itself appear in the history
  4. History entries remain after the account or merchant they refer to is deleted or merged
  5. A new bulk write to a ledger table that is neither recorded nor explicitly exempted makes the test suite fail
**Notes:** History has no backfill, so this must be live before any send.
**Plans**: TBD
**UI hint**: yes

### Phase 6: Reimbursables and Open Questions
**Goal:** User can track money owed back and questions still to answer before closing
**Mode:** mvp
**Depends on**: Phase 5
**Requirements**: AUDIT-06, AUDIT-07, AUDIT-08
**Success Criteria** (what must be TRUE):
  1. User can mark an expense reimbursable, track it until repaid, and export the list to CSV (PR #14)
  2. User can attach an open question to a transaction and see all open questions in one list
  3. Re-importing a file restores splits once, with nothing double-counted
**Notes:** #14 shares `entry.rb` and `transaction.rb` with #13, so it merges after Phase 5.
**Plans**: TBD
**UI hint**: yes

### Phase 7: Statement Reconciliation and Sign-Off
**Goal:** User can show that a statement period matches the books and mark it done
**Mode:** mvp
**Depends on**: Phase 2
**Requirements**: REVIEW-01, REVIEW-02
**Success Criteria** (what must be TRUE):
  1. User can reconcile a statement and see whether the balance movement equals the account's transactions for the period (PR #2)
  2. User can sign off a reconciled statement period and later see that it was signed off
**Plans**: TBD
**UI hint**: yes

### Phase 8: Period Exports and Subscription Audit
**Goal:** User can hand over month-end figures and find wasted subscription spend
**Mode:** mvp
**Depends on**: Phase 2
**Requirements**: REVIEW-06, REVIEW-07
**Success Criteria** (what must be TRUE):
  1. User can export monthly balances and net worth to CSV (PR #4)
  2. User can export the same figures to XLSX
  3. User can run a subscription audit that lists forgotten and doubled-up subscriptions (PR #1)
**Plans**: TBD
**UI hint**: yes

### Phase 9: QuickBooks Sync Core
**Goal:** Admin controls exactly what would be sent, and nothing can be sent twice
**Mode:** mvp
**Depends on**: Phase 6
**Requirements**: SYNC-01, SYNC-02, SYNC-03, SYNC-04, SYNC-05, SYNC-06, SYNC-07, SYNC-08
**Success Criteria** (what must be TRUE):
  1. Admin can turn sync on behind the preview toggle, with every account off by default and the start date set to the connect day (PR #7)
  2. Admin can map accounts and categories and mark a transaction, category or account do-not-send; unmapped and do-not-send items are never sent
  3. User can see what is ready, sent, held and failed with the reason for each, and can preview exactly what the first send will post
  4. A posting QuickBooks may already hold (refused repeat, timeout, closed period) is parked on every exit path, and user can release it only after confirming it is not in QuickBooks
  5. After a family data reset, restore or move, the record of what was sent is still there and sending stays paused until a person confirms
**Research:** Needs phase research (shared with Phase 11): error codes per entity and `requestid` retention.
**Notes:** Check the #7 diff for do-not-send and first-send preview before building them. Fix the park rule once, in the shared `Outbox`.
**Plans**: TBD
**UI hint**: yes

### Phase 10: Books Check
**Goal:** User can see in one place whether a period is ready to close
**Mode:** mvp
**Depends on**: Phase 9
**Requirements**: REVIEW-03, REVIEW-04
**Success Criteria** (what must be TRUE):
  1. User can open a books check page for a period that counts uncategorized, pending, foreign-currency and unconfirmed-transfer items (PR #5)
  2. User can drill into each count and see the items behind it
  3. The same page shows the period's QuickBooks sync state: ready, held, parked and failed
**Plans**: TBD
**UI hint**: yes

### Phase 11: QuickBooks Online Posting
**Goal:** Transactions post to QuickBooks Online as the right entries, each exactly once
**Mode:** mvp
**Depends on**: Phase 9
**Requirements**: QBO-01, QBO-02, QBO-03, QBO-04, QBO-05, SYNC-09
**Success Criteria** (what must be TRUE):
  1. Admin can connect a company with their own Intuit app credentials over OAuth, sandbox by default, with credentials and tokens encrypted at rest (PR #9)
  2. Expenses, deposits and transfers post as the matching entity type, a bank payment of a card posts as a credit card payment, and the payee is a vendor reference, not only memo text
  3. A repeated send reuses the same request id and payload after a lookup, never creates a second entry, and automatic repeats stop after 24 hours
  4. When the connection expires or is revoked, user sees a reconnect state, and nothing is lost or sent twice after reconnecting
  5. When Intuit throttles, sync waits and then continues within the rate limits
**Research:** Needs phase research: error codes per entity, `requestid` retention, the production-key questionnaire and which calls are metered.
**Notes:** The duplicate-on-refused-repeat defect in #9 must be fixed before merge. Keep `requestid` at 36 characters or less. Installs that already ran `security:backfill_encryption` must run it again. Start the Intuit production-key registration early; it can lead the code.
**Plans**: TBD
**UI hint**: yes

### Phase 12: QuickBooks Online Proof and Tie-Out
**Goal:** Send-once is proven against real QuickBooks Online, not only against stubs
**Mode:** mvp
**Depends on**: Phase 11 (and Phase 5 live before the first send)
**Requirements**: QBO-06, QBO-07, REVIEW-05
**Success Criteria** (what must be TRUE):
  1. Send, repeat, closed-period and duplicate cases behave as specified against a real sandbox company, and the real responses are recorded as test fixtures
  2. User can compare, per account and month, what Sure sent against what QuickBooks holds
  3. One real period is sent to a production company and ties out with zero duplicates
**Notes:** Run in order: sandbox, comparison, production pilot. The pilot enables real outbound sends, which is a cutover gate.
**Plans**: TBD
**UI hint**: yes

### Phase 13: QuickBooks Desktop
**Goal:** A QuickBooks Desktop user gets the same postings with the same send-once guarantee
**Mode:** mvp
**Depends on**: Phase 12
**Requirements**: QBD-01, QBD-02, QBD-03
**Success Criteria** (what must be TRUE):
  1. Admin can download a connection file and connect QuickBooks Desktop through the Intuit Web Connector with a one-time password (PR #11)
  2. Queued postings arrive in QuickBooks Desktop when the Web Connector polls, under the same send-once and park rules as Online
  3. Sync works with a real company file over public HTTPS before it is offered outside preview
**Research:** Needs phase research: qbXML status codes, closing-date password behavior, unattended Web Connector use and product support dates.
**Notes:** Needs a Windows PC with a real company file. Without one, keep #11 unmerged and do not claim Desktop support.
**Plans**: TBD
**UI hint**: yes

## Progress

**Execution Order:**
Phases execute in numeric order. Decimal phases run between their surrounding integers.

| Phase | Plans Complete | Status | Completed |
|-------|----------------|--------|-----------|
| 1. Checks Visible and Upstream Caught Up | 0/TBD | Not started | - |
| 2. Gated and Audit-Clean Main | 0/TBD | Not started | - |
| 3. 1099 Vendor Worksheet | 0/TBD | Not started | - |
| 4. Import and Display Fixes | 0/TBD | Not started | - |
| 5. Change History and Closing Date | 0/TBD | Not started | - |
| 6. Reimbursables and Open Questions | 0/TBD | Not started | - |
| 7. Statement Reconciliation and Sign-Off | 0/TBD | Not started | - |
| 8. Period Exports and Subscription Audit | 0/TBD | Not started | - |
| 9. QuickBooks Sync Core | 0/TBD | Not started | - |
| 10. Books Check | 0/TBD | Not started | - |
| 11. QuickBooks Online Posting | 0/TBD | Not started | - |
| 12. QuickBooks Online Proof and Tie-Out | 0/TBD | Not started | - |
| 13. QuickBooks Desktop | 0/TBD | Not started | - |

---
*Created: 2026-12-28. Coverage: 49/49 v1 requirements.*
