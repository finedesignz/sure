# Pitfalls Research

**Domain:** Bookkeeping features (QuickBooks Online and Desktop one-way sync, books close, 1099 reporting) added to a fork of a Rails personal-finance app
**Researched:** 2026-12-28
**Confidence:** MEDIUM. Intuit limits, request ID, minor version, token lifetime, partner program and IRS threshold claims are from official pages (HIGH). Sync behaviour against real QuickBooks is untested (LOW until proven).

## How to read this

Code findings come from keyword reads of the diffs of PRs #7, #9, #11, #13 and #15 and from the PR bodies on 2026-12-28. Nothing was run or reproduced. "Read in code" means the line exists; the failure it would cause is inference until a test shows it.

Suggested phase names used below:

| Phase | Content |
|-------|---------|
| A | Merge gate: full checks required on fork PRs |
| B | Upstream catch-up (287 commits) |
| C | Land independent PRs (#8 first, then #1, #4, #6, #10, #12, #16, #17) |
| D | 1099 report (#15), time-boxed |
| E | Books close, review, audit trail (#2, #5, #13, #14) |
| F | Sync core and QuickBooks Online (#7, #9) |
| G | Online proof: sandbox, then production pilot |
| H | QuickBooks Desktop (#11) and proof |
| Ongoing | Upstream maintenance |

PR #3 stays held (PROJECT.md).

## Critical Pitfalls

### Pitfall 1: A repeat send is treated as if it were the first send

**What goes wrong:**
A create times out, but QuickBooks stored it. The repeat is refused or blocked locally. The posting is then marked rejected or planned again with a new request ID, and the transaction enters the books twice.

**Why it happens:**
"Refused" is read as "nothing stored". That is only true for the first send. The PR #9 body says this is open and must be fixed before merge (edited record number, manual "Try again", account replaced in between).

Read in code: the courier's repeat path looks the record up, checks `may_repeat?`, then calls `reject_closed` if the books are closed. If the lookup missed a stored record, that path marks it rejected, which the model documents as "QuickBooks holds nothing". This looks like the same class of fault and needs a test.

**How to avoid:**
- One invariant: once a request has been handed over without an answer, only a positive match or an explicit human decision can leave the "unconfirmed" state.
- No path (refusal, closed period, account change, disconnect, retry button) may discard or reject a posting with `attempts > 1` or `handed_over`.
- Test as a table: every exit path crossed with first send and repeat send.

**Warning signs:**
`discard!` or `reject!` reachable from a repeat; two postings for one entry in logs; same date and amount twice in QuickBooks.

**Phase to address:** F. Blocks merge of #9.

---

### Pitfall 2: Trusting `requestid`, `DocNumber` or a memo tag as a permanent duplicate guard

**What goes wrong:**
Each guard has a hole. A repeat after the guard fails creates a second record.

**Why it happens:**
- Intuit says a repeated `requestid` returns the original response (max 50 characters, unique per company). The page read does not state how long IDs are remembered.
- Intuit says `DocNumber` (max 21 characters) is not an idempotency key, and recommends querying before retry.
- Read in code: Purchase and JournalEntry are looked up by `DocNumber`; Deposit and Transfer by a `PrivateNote` tag within 31 days of the date. A user who edits the number, the note or moves the date past 31 days hides the record. Desktop uses the same 31-day window.

**How to avoid:**
- Keep the current order: look up, then repeat with the same request ID and same bytes.
- Put an age limit on automatic repeats (for example 24 hours). After that, show the posting for a human to match. A late book is better than a wrong one.
- Add a reconciliation report: count and sum of sent postings versus tagged records in QuickBooks for the period.
- In the sandbox, confirm `DocNumber` is queryable and preserved for Purchase and JournalEntry, with "Custom transaction numbers" both on and off.

**Warning signs:**
Postings unconfirmed for more than a day; report counts differ.

**Phase to address:** F (age limit), G (proof).

---

### Pitfall 3: Duplicates from outside the retry path

**What goes wrong:**
The retry logic is correct and the books still double.

**Why it happens:**
1. **QuickBooks bank feeds** import the same bank and card activity. A user clicks "Add" instead of "Match".
2. **History already entered** by hand, by a previous import file or by the IIF export overlaps the sync start date.
3. **A new entry ID for the same real transaction** (CSV re-import, provider re-link, account re-creation). Uniqueness is on `(quickbooks_item_id, entry_id)`; relink handling is a matching heuristic.
4. **Switching edition** (Desktop to Online or back). Read in code: prior-send history is scoped by `edition` and `company_key`, so the other edition does not see it.
5. **Database restore or clone.** Postings made after the backup are forgotten and look unsent. A staging copy holds live tokens and can post to real books.

**How to avoid:**
- Connect screen: state the start date rule (after the last date already in QuickBooks) and the bank-feed rule. Default the start date to the connect day (already planned).
- Before the first send into a non-empty period, warn on same date and amount matches.
- On restore or clone, force `sending_enabled` off until a reconciliation run passes. Never run non-production with production Intuit credentials.
- Block or warn when a second edition is connected for the same company.
- Add tests for re-import after send and for account re-link.

**Warning signs:**
"Possible duplicate" candidates in the start month; a burst of ready items after an import or restore.

**Phase to address:** F (guards), G (pilot checklist).

---

### Pitfall 4: Proving sync with hand-written stubs only

**What goes wrong:**
Every test passes, then the first real company refuses the payloads or silently stores them differently.

**Why it happens:**
The tests use responses written from documentation. PR #9 and #11 both say they were never run against real QuickBooks. Stubs encode the author's assumptions, including error codes. The code treats `600` and `6140` as "already sent" and `610` and `2500` as "account gone". Secondary sources list `6140` as duplicate document number and `6200`/`6210` as closed period; an old Intuit blog uses `6210` for both, so do not assume the meaning of any code.

**How to avoid:**
Run a written scenario list in a sandbox and record real responses as fixtures: each entity type, card payment as journal entry, card refund, deposit against an expense account, card account with no subtype, repeat of the same `requestid`, lookup miss, closed period, inactive account, duplicate number, multicurrency, a non-US company if one is in scope (tax codes may be required there).

Sandbox is not production: different host and keys, sample data, and unmetered. Finish with a small production pilot (a few transactions, compare in QuickBooks, then enable).

**Warning signs:**
No recorded real response in the repo; "proven" claimed from a green suite.

**Phase to address:** G and H. Do not mark the requirement done before them.

---

### Pitfall 5: Treating the OAuth connection as permanent

**What goes wrong:**
Sending stops with `invalid_grant`, sometimes unnoticed until period close.

**Why it happens:**
- Since Intuit's November 2025 policy, refresh tokens last at most 5 years. For the accounting scope, the first ones expire in October 2028.
- The refresh token is replaced periodically, and the newest value must be stored. The PR code assumes about daily and takes a row lock because reuse voids it (cadence and reuse rule not confirmed in an official page during this research).
- If the request that saved the new token rolls back, the new token is lost.
- A company admin losing the role also breaks the connection.

**How to avoid:**
- Keep the row lock. Make sure the token save commits on its own, not inside a larger transaction that can roll back.
- Show a reconnect banner and notification on `invalid_grant`. Store the connect date and warn before the 5-year end.
- Set the "Reconnect URL" in the Intuit app settings (Intuit announced it as mandatory from early 2026).
- Reconnecting must keep the same `company_key` and posting history.

**Warning signs:**
Ready queue grows while nothing is sent; token warnings in logs.

**Phase to address:** F (handling), G (test disconnect and reconnect).

---

### Pitfall 6: Each member's own Intuit app is assumed to just work

**What goes wrong:**
Sandbox works; production connect fails or is blocked.

**Why it happens:**
- Production keys need app details and an assessment questionnaire in the developer portal.
- Production redirect URIs are reported to require public HTTPS, not localhost (forum-level source, verify in the portal).
- All apps are in the Intuit App Partner Program. The free Builder tier caps metered "CorePlus" reads (queries, account reads) at 500,000 per calendar month and blocks calls above it. Creates are unmetered; sandbox is unmetered. Volume here is far below the cap, but do not add polling.

**How to avoid:**
- Do one real production-key registration early and write the steps into the connect page and docs.
- Cache the chart of accounts; query only for lookups.

**Warning signs:**
Self-hosted install has no public HTTPS URL; questionnaire not started when the pilot is scheduled.

**Phase to address:** Start the registration during F so it does not delay G.

---

### Pitfall 7: Closed periods handled only on one side

**What goes wrong:**
Late or back-dated transactions are refused by QuickBooks, or the fork's closing date and QuickBooks' closing date disagree. Or a closing-date password lets an API write land in a filed period.

**Why it happens:**
There are two independent closing dates. PR #13 flags later edits and does not block them. PR #9 reads QuickBooks' `BookCloseDate`, which the code notes some plans do not report. PR #11 reads the Desktop company closing date.

**How to avoid:**
- Show both dates side by side and warn when they differ.
- Keep "refused, books closed" as a first-time-send outcome only (see Pitfall 1).
- Never change the transaction date automatically to get it accepted.
- Test with and without a closing-date password in both editions.

**Warning signs:**
Rejected items with code `closed`; sent items dated before the fork's closing date.

**Phase to address:** E (define behaviour), G and H (prove).

---

### Pitfall 8: Audit trail that misses writes

**What goes wrong:**
The history looks complete and is not. An accountant relies on it.

**Why it happens:**
- `update_all`, `delete_all`, `insert_all` and `import!` skip callbacks. CONCERNS.md counts 220 `update_all`/`delete_all` sites in `app`.
- PR #13 adds explicit `LedgerChange.capture` for some bulk paths. Read in code: a row is written only when there is a user or the change touches a closed period, so background changes in open periods are not logged.
- Every upstream merge can add new bulk write paths.
- Splits, transfers, account deletion (deliberately skipped), trades and valuations need their own decisions.

**How to avoid:**
- Write down what the trail covers and show that on the history page.
- Add a test that lists bulk-write sites on entries and transactions and fails on a new, unclassified one. Re-run it after each upstream merge.
- Make history rows append-only.

**Warning signs:**
A value changed with no history row; new upstream importers or reconcilers.

**Phase to address:** E, then Ongoing.

---

### Pitfall 9: 1099 totals that are wrong in both directions

**What goes wrong:**
Vendors are reported who should not be, or missed.

**Why it happens:**
- IRS 2026 instructions: the general 1099-MISC threshold is now $2,000. Exceptions remain ($10 royalties, $600 gross proceeds to an attorney), backup withholding is reportable at any amount, and payments to corporations are generally exempt except legal and some medical and other listed cases. PR #15 applies one figure (`year >= 2026 ? 2_000 : 600`) and has no payee type.
- Card and third-party network payments are reported on 1099-K, not by the payer. Read in code: only `accountable_type == 'CreditCard'` is treated as card. Debit card and payment-app payments from a bank account count toward the total.
- Merchants are merged by `lower(btrim(name))`. Two payees with one name merge; one payee with two spellings splits and may fall under the threshold.
- Transactions with no merchant are excluded from the threshold test.
- Secondary sources say $2,000 is inflation-indexed after 2026, so the hardcoded figure goes stale.

**How to avoid:**
- Label it a preparation worksheet, not a filing.
- Add a per-vendor flag (reportable, exempt, unknown) and a per-payment or per-account payment method (card or payment app).
- Allow explicit vendor merge; show "similar names" and the no-merchant total prominently.
- Never net or convert silently; keep the unconverted count visible.

**Warning signs:**
Near-duplicate merchant names; large no-merchant total; payment-app payees over the threshold.

**Phase to address:** D. Time-critical: 2026 1099-NEC filing is due Feb 1, 2027 (Jan 31 is a Sunday).

---

### Pitfall 10: Merging 17 PRs on self-reported results

**What goes wrong:**
Each PR was green alone on an old base. The merged result is broken.

**Why it happens:**
- GitHub shows only `coord-integrity`. Test tables in PR bodies were written by the authoring sessions.
- PR #9 and #11 bodies say "not cleared to merge"; the external review said NEEDS-WORK and three reviewer seats were unavailable.
- Parts of the reported runs (full system suite) are from earlier commits.
- The PRs report that `bundler-audit` already fails on `main`.
- GitHub "MERGEABLE" means no text conflict with the current base, not that it works.

**How to avoid:**
- Phase A first: required checks running full tests, system tests, RuboCop, ERB lint, Biome, Brakeman and the encryption tests with throwaway keys. Get `main` green, including the audit (#8).
- Run them on the merged head of each PR, after updating it from `main`. One merge at a time.
- Treat PR body claims as leads. Re-run QC with working seats.
- Check that CI also triggers for PRs whose base is not `main` (#9, #11).

**Warning signs:**
Merge with only `coord-integrity` green; "passed on commit X" where X is not the head.

**Phase to address:** A, then every merge.

---

### Pitfall 11: Merge order, migrations and stacks

**What goes wrong:**
`db/schema.rb` loses tables or columns in a hand-resolved conflict; fresh installs differ from upgraded ones; stacked branches conflict with their own parent.

**Why it happens:**
- Upstream has 17 new migrations since the merge base, dated up to `20261226130000`, later than the fork's `20261224180000` to `20261225040000`.
- Five PRs add migrations; `config/routes.rb` is shared widely.
- Squash-merging #7 makes #9 and #11 carry duplicate commits.

**How to avoid:**
- Catch up with upstream before landing features (B before E and F), so conflicts are solved once.
- Never hand-edit `schema.rb`. In CI, build the database two ways (schema load, and migrate from upstream's schema) and compare.
- Merge the stack bottom-up with merge commits, or `rebase --onto` the children after each squash.
- Suggested order: #8, small independent fixes, then #13 and #14 together as one integration step (both touch `entry.rb`/`transaction.rb`), then #7, #9, #11.
- Do not renumber migrations once any install has run them.

**Warning signs:**
`schema.rb` diff removes lines unrelated to the PR; `db:migrate:status` shows "NO FILE".

**Phase to address:** B, E, F, H.

---

### Pitfall 12: The fork drifts until it cannot be merged

**What goes wrong:**
Upstream merges become multi-day work, get postponed, and security fixes stop arriving.

**Why it happens:**
287 commits in about two weeks. Overlap already exists: PR #13 shares 12 files with upstream changes (`entry.rb`, `transaction.rb`, `current.rb`, `family.rb` and others); PR #7 shares `family.rb`, `user.rb`, `routes.rb`, `schema.rb`.

**How to avoid:**
- Merge `upstream/main` on a fixed schedule (weekly), never rebase published `main`.
- Keep fork code in new namespaced files; reduce edits to core models to one-line includes; group fork routes in a separate drawn route file.
- Offer generic fixes upstream (#6, #12, #16, #17) so they stop being fork debt.
- Keep a short list of every upstream file the fork edits, and re-test those after each merge.

**Warning signs:**
More than about 100 commits behind; same conflict resolved twice.

**Phase to address:** B, then Ongoing.

---

### Pitfall 13: Building Desktop as if it were a second REST connector

**What goes wrong:**
It passes tests and never completes a run on the accounting PC.

**Why it happens:**
- The Web Connector polls; the server cannot push. Nothing happens unless the PC is on, the connector runs, and QuickBooks allows access to the company file.
- SSL is required; self-signed certificates are for testing only (Intuit QBWC guide). Web Connector 2.1.0.30 and older supports only TLS 1.0, which a modern proxy will refuse.
- The user types the password into the Web Connector, which sends it on each run.
- qbXML is strict about element order and version. PR #11 sends version 13.0; country editions differ.
- Name references break on rename; `ListID` is stable. Query large result sets with iterators: no iterator was found in the PR #11 diff, and answers over 5 MB are refused, so the lost-answer lookup can fail in a busy company.
- Text outside ASCII is sent as numeric references; verify accents and length limits in a real company file.
- Stated limit: a repeat can double if QuickBooks forgets the message ID within three days and someone edits the tag and date, amount or type.
- Intuit stopped selling new US Pro Plus and Premier Plus subscriptions after Sept 30, 2024 (Enterprise unaffected), so the audience shrinks.

**How to avoid:**
- Before merging #11, confirm a real Desktop company file and a Windows PC are available. Without them, keep it unmerged or behind the gate and do not claim it.
- Test: unattended run, QuickBooks closed, wrong file open, moved file, expired ticket, mid-run kill, closed period, accented names, multi-user mode.
- Store `ListID` after first match; add an iterator or narrower query for lookups.
- Surface Web Connector errors in the support log (`DebugLogEntry.capture`).

**Warning signs:**
No "last contact" time shown; users report "nothing happens".

**Phase to address:** H.

## Technical Debt Patterns

| Shortcut | Immediate Benefit | Long-term Cost | When Acceptable |
|----------|-------------------|----------------|-----------------|
| Merge on PR-body test claims | Fast landing | Broken `main`, unknown cause among 17 changes | Never |
| Hand-resolving `schema.rb` | Unblocks a merge | Lost tables, install drift | Never |
| Stub-only sync tests | No Intuit setup | Wrong payloads and error codes reach real books | Before merge behind the preview gate, never as proof |
| Automatic retry with no age limit | Fewer manual items | Duplicate after guard expiry | Never |
| Name-based vendor merge | No vendor model | Wrong 1099 totals | Worksheet with visible warnings only |
| Editing upstream core models inline | Short diff now | Conflict on every upstream merge | Only one-line hooks |

## Integration Gotchas

| Integration | Common Mistake | Correct Approach |
|-------------|----------------|------------------|
| QBO throttling | Immediate retry on 429; parallel jobs per company | 500 requests/min and 10/s per company; wait 60 s on 429; one sender per company |
| QBO timeouts | Short client timeout treated as failure | Requests can run to 45 s; any no-answer is "may be stored" |
| QBO batch | Assume atomic or unlimited | Max 30 per batch, 40 batch calls/min; `requestid` 36 characters. Not needed at this scale |
| QBO minor version | Pin an old value | 1-74 were retired Aug 1, 2025; use 75 (the code does) |
| QBO success check | HTTP 200 means stored | Check the body for `Fault` |
| QBO accounts | Reference by name; assume active | Store ID; handle inactive or replaced accounts without losing send history |
| QBWC | Treat a run as transactional | One request at a time, each with its own recovery state |
| qbXML | Treat non-zero `statusCode` as transport error | Check severity per response; `stopOnError` halts later requests |

## Performance Traps

| Trap | Symptoms | Prevention | When It Breaks |
|------|----------|------------|----------------|
| Sync jobs share a small Sidekiq pool (default 3 threads) | Bank syncs wait behind sending | Bound each run; re-enqueue | Initial backfill of hundreds of items |
| Lookup query before every repeat | Slow recovery after an outage | Fetch a date window once per run | Hundreds of unconfirmed items |
| Desktop lookup without iterator | Answer over 5 MB refused | Iterator or narrower filter | Busy company files |
| Planner recomputes the whole queue per page view | Slow review page | Scope by period, paginate | Tens of thousands of entries |

## Security Mistakes

| Mistake | Risk | Prevention |
|---------|------|------------|
| ActiveRecord Encryption left unconfigured (optional in this app) | Intuit client secret and tokens in plaintext | Require keys before connecting; refuse otherwise |
| Skipping `security:backfill_encryption` after #9 | Mixed plaintext and encrypted rows | Release note and deploy step |
| Public Web Connector SOAP endpoint | Password guessing, XML attacks | Keep the PR's throttling and no-DTD parsing; long generated password, digest only |
| Missing family scoping on mappings or postings | One family sends or sees another's books | Cross-family tests on every new controller |
| Production tokens in restored or staging data | Test system writes to real books | Disable sending on restore |
| Intuit response bodies logged in a public-repo bug report or fixture | Financial data leak | Scrub recorded fixtures; log codes and `intuit_tid` only |

## UX Pitfalls

| Pitfall | User Impact | Better Approach |
|---------|-------------|-----------------|
| "Unconfirmed" shown next to a bare "Try again" | User creates the duplicate | "I found it in QuickBooks" and "It is not there" choices with the search details |
| Send-once not explained | Users expect edits to flow | List edited-after-send items with what to change in QuickBooks |
| Waiting reasons hidden | Period closed with unsent items | Books check counts unsent and unconfirmed |
| Raw Intuit error text | User cannot act | Plain reason and next step, keep the code |
| Rounding to 2 decimals everywhere (read in the planner) | Wrong totals for 0 or 3 decimal currencies; split parts not summing | Round by currency precision; assert journal lines balance and splits equal parent; hold unsupported currencies |

## "Looks Done But Isn't" Checklist

- [ ] **Send once:** verify every exit path on a repeat send (Pitfall 1), including closed period and account change.
- [ ] **Online sync:** verify against a sandbox and one production pilot, not stubs.
- [ ] **Reconnect:** verify disconnect then reconnect sends nothing twice.
- [ ] **Desktop:** verify on a real company file over public HTTPS.
- [ ] **Audit trail:** verify bulk edit, rules, bank sync, import, split, merge and delete each produce or deliberately omit history.
- [ ] **Closing date:** verify moving a transaction into or out of the closed period is flagged.
- [ ] **1099:** verify debit card and payment-app payments, merchant variants, no-merchant rows, refunds, non-USD.
- [ ] **Exports:** verify export totals equal on-screen totals and period boundaries.
- [ ] **Merged branch:** verify CI green on the merged head, not on the PR's old base.
- [ ] **Preview gate:** verify jobs and SOAP endpoint also respect it, not only the menu.

## Recovery Strategies

| Pitfall | Recovery Cost | Recovery Steps |
|---------|---------------|----------------|
| Duplicates in QuickBooks | MEDIUM to HIGH (HIGH if period closed or reconciled) | Turn sending off; list records by the Sure tag or number; void or delete in QuickBooks by hand (accountant agrees); fix cause; mark postings sent with the surviving ID |
| Lost posting history after restore | HIGH | Keep sending off; rebuild by matching tags in QuickBooks before enabling |
| Refresh token lost | LOW | Reconnect; confirm same company key |
| Bad schema merge | MEDIUM | Revert the merge; regenerate from migrations in CI; add a corrective migration if deployed |
| Fork far behind | HIGH | Merge upstream in chunks by upstream release, running tests at each |
| Wrong 1099 filed | MEDIUM | Corrected 1099; fix vendor merge or method flags |

## Pitfall-to-Phase Mapping

| Pitfall | Prevention Phase | Verification |
|---------|------------------|--------------|
| 10 Self-reported results | A | Required checks listed on `main`; green on head |
| 11 Migrations and stacks | B, E, F, H | Schema load and migrate give identical schema |
| 12 Fork drift | B, Ongoing | Behind count under threshold weekly |
| 9 1099 totals | D | Fixture year with known expected totals |
| 8 Audit gaps | E | Write-path coverage test |
| 7 Closed periods | E, G, H | Scenario run in both editions |
| 1 Repeat treated as first | F | Table test of all exit paths |
| 2 Weak guards | F, G | Age limit test; sandbox lookup proof |
| 3 Outside-path duplicates | F, G | Re-import, restore and re-link tests; pilot checklist |
| 5 Token lifecycle | F, G | Forced `invalid_grant`; reconnect |
| 6 Production keys | F (start), G | Production connect succeeds |
| 4 Stub-only proof | G, H | Recorded real responses; reconciliation report matches |
| 13 Desktop protocol | H | Full run on a real company file |

**Phases needing deeper research:** F/G (error codes per entity, `requestid` retention, production questionnaire), H (qbXML status codes, closing-date password behaviour, Web Connector unattended setup), D (payee-type rules).

## Gaps (not verified)

- How long QBO remembers a `requestid`: not found on the Intuit field-definitions page or in the 2018 Intuit best-practices blog excerpt; no other scope searched.
- Refresh token rotation cadence, access token lifetime and idle expiry after the 2025 change: not confirmed on the official OAuth page text searched.
- Official meaning of QBO error codes `600`, `610`, `2500`, `6140`, `6200`, `6210`.
- IRS card and payment-network exclusion: not matched in the fetched IRS page text; relies on secondary summaries and the citation in PR #15 (MEDIUM).
- PRs other than #7, #9, #11, #13, #15 were not read at code level. PR #2, #5 and #14 pitfalls are not covered.
- The Web Connector guide was searched by keyword only.

## Sources

Official (HIGH):
- https://static.developer.intuit.com/output_html/qbo/docs/learn/learn-basic-field-definitions.html (request ID, DocNumber, query before retry)
- https://developer.intuit.com/app/developer/qbo/docs/learn/limits-and-throttles
- https://developer.intuit.com/app/developer/qbo/docs/learn/explore-the-quickbooks-online-api/minor-versions
- https://blogs.intuit.com/2025/11/12/important-changes-to-refresh-token-policy
- https://static.developer.intuit.com/output_html/qbo/docs/get-started/partner-faq.html (updated 2026-10-29)
- https://static.developer.intuit.com/resources/QBWC_proguide.pdf
- https://static.developer.intuit.com/output_html/qbdesktop/docs/get-started/get-started-with-quickbooks-web-connector.html
- https://quickbooks.intuit.com/learn-support/en-us/help-article/new-subscriptions/us-quickbooks-desktop-sold-july-2024/L5lkQNq7L_US_en_US
- https://www.irs.gov/instructions/i1099mec
- https://blogs.intuit.com/2017/06/08/top-quickbooks-online-api-errors-and-how-to-handle-them (old; codes need sandbox confirmation)

Secondary (MEDIUM or LOW):
- https://docs.singleops.com/hc/en-us/articles/43339635933339-QuickBooks-Online-Error-Code-Resolutions
- https://www.chargebee.com/docs/billing/2.0/kb/accounting/quickbooks-online-error-code-62006210account-period-closed
- https://reflektlab.ai/blog/quickbooks-web-connector-qbxml
- https://www.nqd.ai/guides/1099-nec-rules
- https://help.developer.intuit.com/s/question/0D5TR000001XPGz0AO/app-works-with-localhost-but-intuit-doesnt-like-redirecturi-for-app-behind-cloudflare-i-keep-getting-the-redirecturi-query-parameter-value-is-invalid

Project: `.planning/PROJECT.md`, `.planning/codebase/CONCERNS.md`, PR bodies and diffs of finedesignz/sure #7, #9, #11, #13, #15, `git` comparison with `upstream/main`.

---
*Pitfalls research for: bookkeeping fork with QuickBooks sync*
*Researched: 2026-12-28*
