# Feature Research

**Domain:** Small-business bookkeeping (one set of books) that feeds an accountant's QuickBooks
**Researched:** 2026-12-28
**Confidence:** HIGH for 1099 rules (IRS primary sources); MEDIUM for QuickBooks behavior (Intuit help and third-party pages, nothing run against a live company); MEDIUM for the gap list (from PR bodies and a grep of PR diffs, not from running the code)

## Summary

- The product is trusted only if three things hold: each transaction reaches QuickBooks once, it does not get counted a second time inside QuickBooks, and a finished period does not move without anyone noticing.
- The 17 open PRs cover most of the surface. The largest missing behaviors: vendor names are not sent as QuickBooks vendors, no "never send this" control was found in the PR text (verify), card payments are posted as journal entries although QuickBooks Online has a `CreditCardPayment` entity, and reconciliation has no sign-off record.
- Time limit: 1099-NEC forms for 2026 payments are due **February 1, 2027** (January 31 is a Sunday). The vendor payments report (PR #15) is needed in January or it misses the year.
- QuickBooks Desktop risk: Intuit no longer sells Pro Plus, Premier Plus or Mac Plus to new subscribers, and Desktop 2024 support ends September 30, 2027 (Enterprise continues). Confirm which edition the accountant runs before spending effort on PR #11.

## Feature Landscape

### Table Stakes (without these the books cannot be trusted)

| Feature | Correct behavior | Complexity | Status |
|---------|------------------|------------|--------|
| Send-once sync core | Claim before send; unanswered request repeated unchanged under the same id after looking for the record; never edit or delete in QuickBooks; disconnect keeps the send history | HIGH | PR #7 |
| Account and category mapping | Each Sure account and category maps to one QuickBooks account, stable across renames. Targets may be balance sheet accounts (owner draw, loan principal, tax liability), not only income and expense | MEDIUM | PR #7, verify targets |
| "Do not send" control | Per account and per category (and per transaction). Needed for money the accountant books another way: payroll, customer payments against QuickBooks invoices, processor payouts | LOW-MEDIUM | Not seen in PR bodies, verify |
| Preview before first send | Shows exactly what will go, from which start date, before anything is irreversible | MEDIUM | Verify in PR #7 |
| Review queue | One list of waiting (with reason), refused, unconfirmed, and changed or deleted after send. Each row says what to do by hand in QuickBooks | MEDIUM | PR #7 |
| Vendor on posted transactions | Payee is matched or created as a QuickBooks vendor (Online `EntityRef`, Desktop payee reference), not only written into the memo. Without it the accountant's vendor and 1099 reports are empty | MEDIUM | **Missing** |
| Bank-feed-safe posting | Exact amount, correct bank or card account, correct date, matchable type. The accountant is told to **Match**, not Add/Categorize | MEDIUM | Partly |
| Closed-period handling | A QuickBooks refusal for a closed period goes to the queue with that reason. Never retried with a changed date | LOW | Untested |
| Proof against real QuickBooks | Sandbox company and a Desktop sample file, every entity type, lost-response retry | HIGH | Not done |
| Reconciliation with sign-off | Statement movement ties to transactions to the cent; the result is recorded (account, period, balance, who, when) and flagged if it later stops tying | MEDIUM | PR #2 does the tie only |
| Pre-close books check | Every blocker to a trustworthy period counted, each count with a list behind it | MEDIUM | PR #5, incomplete |
| Closing date and audit trail | Changes on or before the date are flagged from every writer (people, syncs, jobs); history cannot be destroyed; moving the date is itself logged | MEDIUM | PR #13, gaps |
| Vendor payments (1099) report | Cash-basis totals per payee per calendar year, card and payment-network payments excluded, correct threshold per year | MEDIUM | PR #15, gaps |
| Month-end balances export | Per-account and grouped balances at true month ends | LOW | PR #4, gaps |

### Differentiators

| Feature | Value | Complexity | Notes |
|---------|-------|------------|-------|
| Send only through a chosen or closed date | Send-once plus never-edit means a checked period is far safer to send than a one-day-old import | LOW | Recommend as a setting on the core |
| Open questions hold the send | An unresolved "ask my accountant" item cannot become a permanent QuickBooks entry | LOW | Joins PR #14 to PR #7 |
| Books check as the close screen | When all counts are zero, set the closing date from the same page | LOW | Joins PR #5 and #13 |
| Sent-versus-books tie-out | Per account and month: count and total sent against Sure, so the accountant can verify completeness | MEDIUM | Strongest evidence for the core value |
| Accountant packet | One download: balances, transactions, vendor payments, open questions, reimbursements, reconciliation status | MEDIUM | After the individual exports are right |
| Reimbursable expenses and open questions | Money owed back does not get lost; questions travel with the books | MEDIUM | PR #14 |
| Subscription audit | Saves money; has no effect on book accuracy | MEDIUM | PR #1, lowest priority |
| Receipts sent with the QuickBooks entry | Accountant sees proof without asking | MEDIUM-HIGH | Later. No attachment upload found in PR #7, #9, #11 diffs |

### Anti-Features (do not build)

| Anti-Feature | Why requested | Why problematic | Alternative |
|--------------|---------------|-----------------|-------------|
| Two-way sync, or editing/voiding sent items | "Keep both right" | Two writers overwrite the accountant's corrections; already out of scope | List changes for a person |
| IIF or CSV import as a second path into QuickBooks | Fallback when sync fails | Two paths into one ledger produce duplicates | Keep PR #3 held |
| Automatic resend with a new id after a refused or unclear send | Empties the queue | Main source of double entries | Person decides |
| Automatic duplicate deletion or merging in QuickBooks | Convenience | Destroys accountant data | Flag only |
| Full general ledger, P&L close, adjusting entries, depreciation, accruals | "Real bookkeeping" | Competes with QuickBooks; accountant owns these | Feed QuickBooks |
| Invoicing, bills/AP, payroll, sales tax calculation | Common in accounting tools | Large and regulated | QuickBooks |
| 1099 filing, e-file, or TIN storage/matching | "Finish the job" | Sensitive data and filing rules; 10+ returns must be e-filed | Export totals; keep only a "W-9 on file" flag |
| Hard lock that blocks bank syncs after close | "Closed means closed" | Real late items get dropped and balances drift from the bank | Accept and flag "After close"; confirm interactive edits |
| Line-by-line tick-off reconciliation copy of QuickBooks | Familiar | Sure already imports from the bank; the accountant reconciles in QuickBooks too | Balance-plus-activity tie with sign-off |
| "Unused subscription" claims or auto-cancel | Looks smart | Sure sees charges, not usage | List candidates |
| Multi-entity or multi-client books | Accountants have many clients | Out of scope | One set of books |

## Correct Behavior by Target Feature

### QuickBooks posting: entity types

| Sure movement | QuickBooks Online | QuickBooks Desktop (qbXML) | Note |
|---------------|-------------------|----------------------------|------|
| Expense from bank or cash | `Purchase` (Cash or Check) | `CheckAdd` | |
| Card charge | `Purchase` (CreditCard) | `CreditCardChargeAdd` | |
| Card refund or credit | `Purchase` with `Credit=true` | `CreditCardCreditAdd` | |
| Money into a bank account | `Deposit` | `DepositAdd` | Customer invoice payments must be excluded or they double count income |
| Bank to bank | `Transfer` | `TransferAdd` | One posting for both sides |
| Bank pays card | **`CreditCardPayment`** | Test which of check, transfer or journal entry the accountant can match | PR #9 uses `JournalEntry`. Intuit added the `CreditCardPayment` API in 2020 and lists card payments as matchable bank-feed records |
| Anything else between balance sheet accounts | `JournalEntry`, balanced | `JournalEntryAdd` | Last resort |

Duplicates:

- Online `requestid` (36 characters max) returns the first response for a repeat. Its retention period was not found, so the look-up-first rule in PR #9 is required, not optional.
- QuickBooks-side duplicates come mostly from the accountant's bank feed. Intuit suggests matches by equal amount from 90 days before to 20 days after the transaction date; already reconciled records are not suggested and the feed line should be excluded.
- Overlap at cut-over: the start date must be after whatever the accountant already imported (old IIF/CSV files included).

### Period close, change history, reconciliation

- QuickBooks model: one closing date; edits on or before it raise a warning or ask for a password; admins can move it; an "Exceptions to Closing Date" report and an audit log show what changed, settings changes included. PR #13's warn-and-record design matches this.
- QuickBooks reconciliation: beginning balance equals the prior statement's ending balance, finishes at a $0.00 difference, saves a report, and a discrepancy report lists reconciled transactions changed later. Sure needs the sign-off record and the "changed since reconciled" flag; it does not need the tick boxes.
- Credit cards are covered by a cash-account tie (`Account#balance_type` returns `:cash` for CreditCard); loans are non-cash and are not.

### 1099-NEC / 1099-MISC

| Payments made in | General threshold (NEC services; MISC rents, other income, prizes, medical) | Source |
|------------------|---------------------------------------------------|--------|
| 2025 and earlier | $600 | Prior rule |
| 2026 (tax year 2026) | $2,000 | IRS Instructions for 1099-MISC/NEC, Rev. December 2026 |
| 2027 (tax year 2027) | $2,100 | Rev. Proc. 2026-35, section 3.52 |
| 2028 onward | Indexed yearly | 26 U.S.C. 6041(h) |

- Fixed floors, not indexed with the above: royalties $10; gross proceeds paid to an attorney $600 (MISC box 10); direct sales for resale $5,000.
- **Excluded by payment method:** payments by credit card or payment card, and third-party network transactions, are reported on 1099-K by the settlement entity and are not reported on 1099-MISC/NEC. So debit card and payment-network (PayPal goods and services, Venmo business) payments come out; check, ACH, wire and cash stay in. Zelle is commonly treated as a bank transfer that stays in (LOW confidence, not verified here).
- The payer applies no 1099-K threshold to this exclusion. The 1099-K filing threshold ($20,000 and more than 200 transactions for third-party networks) only decides whether the network files.
- **Excluded by payee or nature:** corporations, including LLCs taxed as C or S corporations (exceptions: attorneys' fees, medical and health care payments, attorney gross proceeds); merchandise, telephone, freight, storage; rent paid to property managers; employee wages and reimbursements (W-2).
- Backup withholding, if any was withheld, requires a form regardless of amount.
- Deadlines for 2026 payments: 1099-NEC to recipient and IRS by February 1, 2027. 1099-MISC to IRS by March 1 (paper) or March 31, 2027 (electronic).
- State thresholds can differ. Not researched.

The report therefore needs: a threshold chosen by payment year; per-vendor status (reportable / exempt / unknown) and W-9 flag; a payment-method override where Sure cannot tell debit card or network payments from bank payments; a category-to-box hint (services vs rent); a "no merchant" and "near threshold" view. The accountant decides what is filed.

## Active Items: Gaps a Requirement Should Close

| PROJECT.md item | Requirement-ready gaps |
|-----------------|------------------------|
| Sync core (#7) | Do-not-send control; first-send preview; a transaction matched as a transfer or re-currencied between claim and hand-off must not go out stale; docs match parked-repeat behavior; deletions after send appear in the queue |
| QuickBooks Online (#9) | Refused *repeat* must not free the posting (duplicate risk, fix before merge); Transfers account refuses income and expense types; send vendor as `EntityRef`; use `CreditCardPayment` for card payments; readable sign-in error; closed-period refusal; confirm what Intuit requires for production keys |
| QuickBooks Desktop (#11) | Lost-transaction search misses items re-dated beyond 31 days; company currency correctable; answers over 5 MB do not block recovery; failures reach the support log; payee on checks and card charges; accented names; closing-date refusal |
| Sandbox and Desktop proof | Per entity type: create, match against a bank feed line, lost response then retry, refusal, closed period |
| Reconciliation (#2) | Sign-off record; later-change flag; show months with no statement; opening balance matches prior closing |
| Books check (#5) | Add: missing or mismatched statements, stale or failed bank connections, likely duplicates, edits after close, open questions, QuickBooks queue items, payments with no payee; make foreign-currency count drillable |
| Audit trail and close (#13) | Record closing-date changes; deleting or merging an account must not erase history; track merchant merge/rename, notes and tags; decide whether pre-date rows get flagged |
| Reimbursements and questions (#14) | Link the repayment transaction to the expense so it offsets rather than inflates income; aging; receipts; flags survive split edits |
| Vendor payments (#15) | Year-based threshold (2,100 for 2027, not only 2,000/600); vendor status and W-9 flag; method override; refunds net against the vendor |
| Balances export (#4) | Per-account columns (PR describes group totals); rows on real month ends; final partial row labelled with its date |
| Subscription audit (#1) | "Keep / not a duplicate" memory so dismissed items stay dismissed; annual cost |
| #6, #12, #16, #17, #8, #10, CI, upstream sync | Correctness and upkeep, not features; not researched. Acceptance: fix holds with a regression test, checks required on PRs |

## Feature Dependencies

```
Upstream sync + CI required checks
    -> Sync core (#7)
           -> Online (#9) -> sandbox proof
                   -> Desktop (#11) -> sample company file proof

Mapping + do-not-send -> first real send
Vendor on posting     -> first real send   (sent items are never edited)
CreditCardPayment     -> first real send   (same reason)

Audit trail (#13) -> reconciliation "changed since" flag
                  -> books check "edited after close"
Reconciliation (#2) + Books check (#5) + Closing date (#13) -> close screen
Open questions (#14) -> send hold (core)
Vendor cleanup (existing merchant merge) -> 1099 report (#15)
                                         -> QuickBooks vendor matching
```

- Anything that changes what gets posted must land **before** the first production send. Sent entries cannot be repaired by the app.
- #15, #4, #1 and #2 do not depend on QuickBooks and can ship early. #15 has the date pressure.
- #13 and #14 touch the same models; merge them one after the other.

## MVP Definition

### Launch With (v1)

- [ ] Vendor payments report with year-correct threshold (due February 1, 2027)
- [ ] Sync core plus Online, with duplicate fix, vendor, card payment type, do-not-send and preview, proven in a sandbox
- [ ] Reconciliation with sign-off, books check, closing date with indestructible history
- [ ] Month-end balances export with per-account columns

### Add After Validation (v1.x)

- [ ] Desktop sync -- after the accountant's edition is confirmed and Online is proven
- [ ] Send-through-closed-date setting, question hold, sent-versus-books tie-out
- [ ] Reimbursements and questions

### Future Consideration (v2+)

- [ ] Receipt upload to QuickBooks, accountant packet
- [ ] Subscription audit polish

## Feature Prioritization Matrix

| Feature | User Value | Implementation Cost | Priority |
|---------|------------|---------------------|----------|
| 1099 report fixes | HIGH | LOW | P1 |
| Sync core + Online + proof | HIGH | HIGH | P1 |
| Vendor, card payment, do-not-send, preview | HIGH | MEDIUM | P1 |
| Reconciliation, books check, close | HIGH | MEDIUM | P1 |
| Balances export | MEDIUM | LOW | P1 |
| Desktop sync | Depends on accountant | HIGH | P2 |
| Reimbursements and questions | MEDIUM | MEDIUM | P2 |
| Subscription audit | LOW | LOW | P3 |

## Open Questions

- Which QuickBooks product and edition does the accountant use, and is the bank feed on? Decides Desktop priority and duplicate risk.
- Does the accountant already book payroll, invoices or processor payouts in QuickBooks? Decides do-not-send defaults.
- Does the Web Connector keep working on a discontinued Desktop version? Not confirmed.
- Can Desktop's `ExternalGUID` be used to find a lost posting instead of a memo tag? Field exists on add requests; query support not confirmed.
- QuickBooks closed-period API error codes (reported as 6200/6210 Online, 3171 Desktop by third parties): confirm in testing.

## Search Ledger for Absence Claims

- "Vendor not sent" and "no attachment upload": added lines of `gh pr diff` for #7, #9, #11 searched, case-insensitive, for `EntityRef|VendorRef|PayeeEntityRef|VendorAdd|merchant|DocNumber|RefNumber|splits?_|attach`. Payee goes to the memo (`PrivateNote`); no vendor reference or QuickBooks upload matched. Code was not run.
- "No do-not-send control": PR #7 body only (first 3800 characters). Treat as unverified.

## Sources

IRS (HIGH):
- https://www.irs.gov/pub/irs-pdf/i1099mec.pdf (Rev. December 2026)
- https://www.irs.gov/instructions/i1099mec
- https://www.irs.gov/pub/irs-drop/rp-26-35.pdf
- https://www.irs.gov/newsroom/irs-issues-faqs-on-form-1099-k-threshold-under-the-one-big-beautiful-bill-dollar-limit-reverts-to-20000

Intuit (MEDIUM-HIGH):
- https://static.developer.intuit.com/output_html/qbo/docs/learn/learn-basic-field-definitions.html (requestid)
- https://blogs.intuit.com/2020/04/06/support-for-vatpayment-and-creditcardpayment-entities-available-in-api
- https://quickbooks.intuit.com/learn-support/en-us/help-article/bank-feeds/match-online-bank-transactions-quickbooks-online/L6qyw0PvP_US_en_US
- https://quickbooks.intuit.com/community/getting-the-most-out-of-quickbooks-11/how-to-close-your-books-for-2026-in-quickbooks-online-a-complete-year-end-guide-377572
- https://quickbooks.intuit.com/community/getting-the-most-out-of-quickbooks-11/how-do-i-reconcile-before-year-end-in-2026-top-year-end-reconciliation-questions-for-quickbooks-online-377636

Third party (LOW-MEDIUM):
- https://bookist.com/blog/close-books-quickbooks-online
- https://csvqbo.com/blog/quickbooks-desktop-discontinued-2026 and https://qbcure.com/quickbooks-desktop-is-being-discontinued-what-it-means-and-what-to-do
- https://quickbooksdesktopapi.com/qbxml/journal-entry-add and /deposit-add
- https://intercom.help/singleops-49bd59/en/articles/15938424-quickbooks-online-error-code-reference-guide

Project: `.planning/PROJECT.md`; bodies of fork PRs #1, #2, #4, #5, #7, #9, #11, #13, #14, #15 (truncated reads, 2026-12-28).

---
*Feature research for: small-business bookkeeping feeding QuickBooks*
*Researched: 2026-12-28*
