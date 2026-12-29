# Architecture Research

**Domain:** One-way outbound ledger sync (QuickBooks Online and Desktop) plus books-close features in a Rails personal-finance fork
**Researched:** 2026-12-28
**Confidence:** HIGH for codebase and PR facts (read from diffs and `upstream/main`), MEDIUM for Intuit behavior (docs read, nothing run against QuickBooks)

## Verdict

1. **Keep the architecture in PR #7 / #9 / #11.** It is a transactional outbox with claim-before-send, lookup-before-repeat and a human review state. Do not redesign it. Harden it.
2. **Fix one thing in the shared core, not in the Online connector:** a posting that may already be stored must never be freed automatically. PR #9 names one path; reading the diffs shows four.
3. **Bring upstream into `main` first**, then land PRs one at a time, updating each branch only when it is next.

Not verified here: no tests, migrations or QuickBooks calls were run. Findings about PR behavior come from reading the added lines of the diffs for #7, #9, #11 and #13.

## Standard Architecture

### System Overview

```
 INBOUND (upstream, unchanged)                 OUTBOUND (fork, PRs #7/#9/#11)

 Banks/brokers                                  QuickBooks Online      QuickBooks Desktop
      |                                               ^                  + Web Connector
      v                                               | REST/OAuth2            |
 <provider>_item -> ProviderImportAdapter             |                        | SOAP, client polls
      |                                        +------+--------+     +---------v----------+
      v                                        | OnlineCourier |     | WebService +       |
 +-----------------------------+               | (push, inside |     | Conversation       |
 | Account / Entry /           |    read only  | a Sync job)   |     | (pull, per session)|
 | Transaction / Transfer      |<----------+   +------+--------+     +---------+----------+
 +--------------+--------------+           |          |                        |
                | callbacks (PR #13)       |          v                        v
                v                          |   +---------------------------------------+
          ledger_changes                   +---| QuickbooksItem: Planner -> Outbox     |
          families.books_closed_on             | ChartOfAccounts, mappings, postings,  |
                                               | posting_entries, logs                 |
                                               +-------------------+-------------------+
                                                                   v
                                                  Review list (retry / settle / unlink)
```

### Component Responsibilities

| Component | Responsibility | Source |
|-----------|----------------|--------|
| `QuickbooksItem` | Connection, edition, start date, sender, send switch; `Syncable` | PR #7 `app/models/quickbooks_item.rb` |
| `QuickbooksItem::Planner` | Decides what is ready and why the rest waits (settling, uncategorized, foreign currency, split changed, unconfirmed transfer); builds documents. Reads domain data, writes nothing to it | PR #7 `planner.rb` |
| `QuickbooksItem::ChartOfAccounts` + `QuickbooksMapping` | Sure account/category to QuickBooks account name and remote id | PR #7 |
| `QuickbooksItem::Outbox` | The only owner of posting state: claim, attempt, confirm, reject, park, retry, settle | PR #7 `outbox.rb` |
| `QuickbooksItem::ReturnedEntries` | Relinks claims when an account is deleted and re-imported, so entries are not re-sent | PR #7 `returned_entries.rb` |
| `QuickbooksItem::Syncer` + follow-up job | Drives delivery and retry timing | PR #7 `syncer.rb` |
| `Provider::QuickbooksOnline`, `OnlineCourier`, `OnlineDocument` | HTTP, OAuth, error classification, lookup | PR #9 |
| `Desktop::{WebService,Conversation,Qbxml,Answer,Soap,SafeXml}`, `QuickbooksWebConnectorSession` | Public SOAP endpoint, one session per connection, qbXML | PR #11 |
| `LedgerChange`, `LedgerAttributed` | Change history and after-close flag | PR #13 |

**Boundaries to hold:**

- Connectors call `Outbox` for every state change. They never write `quickbooks_postings` themselves.
- Outbound code reads `Entry`/`Transaction`/`Transfer` and never writes them.
- `posting_entries` stores ids and a value snapshot (entry, root, account, category, date, amount) with no foreign key to `entries`, so the send record survives deletion of the source row (PR #7 migration). Keep it that way.

### Where it sits relative to inbound sync

`QuickbooksItem` reuses the sync **scheduling** machinery and none of the **import** machinery:

| Inherited | Consequence |
|-----------|-------------|
| `*_items` + `Syncable` is picked up by reflection in `app/models/family/syncer.rb` | Sends run in the nightly family sync with no registration |
| `Sync#perform` takes a Postgres advisory lock per syncable (`app/models/sync.rb`) | Online delivery is single-flight per connection. Do not add a second delivery entry point that bypasses `sync_later` |
| Children of a family sync run beside bank imports | Planner's 1-day settle period (`SETTLE_PERIOD`) is load-bearing; keep it |
| The same reflection list drives `Family::FinancialDataReset` (comment in `family/syncer.rb`) | A reset wipes the send record. **Gap:** exclude QuickBooks tables from reset, or warn and block |

There is no provider adapter and there are no provider accounts, because QuickBooks is a destination (PR #7 body). That is correct. Do not add one.

## Recommended Project Structure

The layout in the PRs follows the repo convention (models and POROs, no service layer). Keep it.

```
app/models/quickbooks_item.rb          # connection aggregate
app/models/quickbooks_item/            # planner, outbox, chart, syncer (core)
app/models/quickbooks_item/online*.rb  # Online connector
app/models/quickbooks_item/desktop/    # Desktop connector
app/models/provider/quickbooks_online.rb
app/controllers/quickbooks_*_controller.rb
```

## Architectural Patterns

### Pattern 1: Outbox with persisted request (already in PR #7)

**What:** "Exactly once" is not available over either transport. Build at-least-once delivery, plus an idempotency key, plus a lookup, plus a human stop.

Order of operations, each committed before the next:

1. **Claim:** insert posting and `posting_entries` under the unique index `(quickbooks_item_id, entry_id)`.
2. **Persist:** `attempt!` stores the exact `request_body` and `request_id` before any bytes leave.
3. **Send.**
4. **Confirm:** store remote type and id.

A claim with no `request_body` was never sent and may be deleted (`release_unsent!`). A claim with one may be stored remotely.

**Gap:** the unique index is per connection. Two connections to the same company are guarded only by a query (`company_posting_entries`), which can race. Low risk with one set of books. Either forbid a second connection per `(edition, company_key)` or accept and document it.

### Pattern 2: "Sent but response lost" reconciliation (already in PR #9 / #11)

| Step | Online | Desktop |
|------|--------|---------|
| Look first | `DocNumber = request_id` for Purchase and JournalEntry; other types: date window of 31 days plus `[Sure <id>]` in `PrivateNote` | Query by type, date window of 31 days, `[Sure <id>]` in memo |
| Found | `confirm!` | `confirm!` |
| Not found, within 3 days, no look-alike | Repeat stored body with same `requestid` | Repeat stored bytes with same message set ID |
| Look-alike, or older than 3 days | `park!` for the member | `park!` for the member |

This matches vendor guidance:

- Intuit recommends `requestid` (36 characters max) and, before retrying a create, querying for the record. `DocNumber` alone does not deduplicate. Retention of `requestid` is not stated on that page.
- qbXML error recovery uses `newMessageSetID` (23 characters max). Resending an identical message set is a status check; a changed one returns 9001. The PR's 20-character id fits.

### Pattern 3: Never free a possibly-stored claim (missing, add to core)

PR #9 body: a refused **repeat** frees the posting although the first send may have been stored, so it can enter twice. The same class of bug appears in these paths:

| Path | Where |
|------|-------|
| `outbox.reject!` on a refused repeat | PR #9 `online_courier.rb#create` |
| `outbox.discard!` on account-gone codes during a repeat | PR #9 `online_courier.rb#create`, `accounts_changed?` |
| `refuse` -> `reject!` on a repeat | PR #11 `conversation.rb#receive_posting` |
| `outbox.release!` -> `discard!` on "refused for now" during a repeat | PR #11 `conversation.rb#receive_posting` |

Desktop is less exposed (it resends only after a lookup found nothing), but the lookup has the limits PR #11 lists.

**Fix in `Outbox`, once,** so no connector can get it wrong:

```ruby
# set in attempt! whenever the posting was already handed over
posting.may_be_stored = true if posting.handed_over?

# reject!, discard!, release!
return park!(posting, message: ...) if posting.may_be_stored?
```

Notes:

- `attempts` cannot stand in for the flag: `retry!` resets it to 0 and Desktop counts lookups in it.
- A parked posting that QuickBooks keeps refusing then needs a third member action, "it is not in QuickBooks, release it", with explicit confirmation. Today the choices are settle or resend (PR #7 `quickbooks_postings` routes).
- The column can go straight into the unmerged create migration in PR #7, if no database has run it (unverified).

### Pattern 4: Period reconciliation (not in any PR)

Sent is not the same as present. A record deleted or edited inside QuickBooks is invisible to Sure. For period close, add a read-only check: list the company's records for the period, match by tag or remote id, and report missing, duplicated and amount-differs. This is the only direct proof of the core value. Reads are metered under Intuit's partner program, so run it on demand, not on a schedule.

## Data Flow

### Send (Online, push)

```
family sync or "sync now" -> QuickbooksItem#sync_later -> SyncJob (advisory lock)
  -> chart.prepare! -> courier.deliver
       -> outbox: release unsent -> relink returned entries
       -> due postings first, then planner.ready -> claim
       -> attempt! (commit body) -> POST requestid -> confirm! / reject! / postpone!
  -> follow-up job at next_send_at
```

### Send (Desktop, pull)

```
Web Connector: authenticate -> session (unique per item)
  loop: sendRequestXML    -> session lock -> company check -> account lookup/add
                             -> attempt! -> qbXML (returned after commit)
        receiveResponseXML -> session lock -> confirm! / lookup result / postpone!
closeConnection -> session.finish! (postpone in-flight, release unsent)
```

No Sidekiq involvement: Web Connector polling is the clock. Desktop retries therefore happen only when the program on the user's PC runs.

### State

```
claimed (no body) --release--> gone
claimed --attempt!--> sending --confirm!/settle!--> sent   (terminal; later edits are only listed)
                      sending --first-send refusal--> rejected --retry!--> gone, replanned
                      sending --unclear--> sending (backoff 2 min to 6 h, 10 attempts) --> parked --> member
```

### Interaction with books-close features

| Pair | State today | Follow-up |
|------|-------------|-----------|
| Closing date (#13) and sync | Independent. Sync checks QuickBooks' own closing date; #13 flags, does not block | Show "changed after close" next to "changed since sent" |
| Books check (#5) and sync | Not connected | Add planner `waiting` counts and needs-attention postings to the check page |
| Splits on re-import (#14) and relink (#7) | Both react to re-imports | Add one test that covers both after #14 lands |

## Build and Merge Order

### Upstream first

Merge `upstream/main` into `main` **before** landing any PR.

Facts (checked 2026-12-28 with `git diff d4ce7a0bc upstream/main`):

- `main` is 287 commits behind; upstream changed 1474 files since the merge base.
- Upstream added 17 migrations, newest `20261226130000`. All PR migrations are older than that.
- `entry.rb` (113 changed lines), `transaction.rb` (29), `syncable.rb` and `current.rb` changed upstream.
- No `quickbooks`, `ledger_change` or `books_closed` match in upstream `app`, `db`, `config`, `lib`, so no competing implementation.

Overlap between each PR's files and upstream changes: #13 12, #14 12, #5 6, #12 6, #7 5, #4 3, #16 3, #8 4, #17 4, #9 2, #11 2, #1 2, #15 2, #2 1, #3 1, #6 0, #10 0.

Landing PRs first would mean resolving one large upstream merge against 16 new features at once. Syncing first means each PR resolves only its own overlap, with CI showing which side broke.

**Rules:**

1. Sync by merge commit. Never squash or rebase an upstream sync; that loses the merge base and every later sync conflicts again.
2. Update a PR branch only when it is next to merge.
3. Stack: merge `main` into core, core into online, online into desktop. Land with merge commits, retargeting the next PR to `main`. Squashing the base would replay its changes as conflicts.
4. Never hand-merge `db/schema.rb`. Take `main`'s copy and regenerate by running the PR's migration on a throwaway database. A schema load marks older migration versions as applied, so a table dropped in a bad resolution goes missing silently.
5. Retimestamp the PR migrations after upstream's newest, if no database has run them.

### Order

| Step | Work | Why here |
|------|------|----------|
| 0 | Required CI checks: tests, lint, Brakeman, migrate-from-previous-schema | Only `coord-integrity` runs today; PR test results are self-reported |
| 1 | Upstream sync PR | Base for everything |
| 2 | #8 gems | #13 says not before #8. Re-check what upstream already updated |
| 3 | #16, #17, #6, #12, #2 | No migrations, no routes; #17 before #15 and #5 (shared controllers) |
| 4 | #13 audit trail | Most upstream overlap, touches the entry hot path. History has no backfill, so earlier is better and it is live before any send |
| 5 | #14 reimbursables, questions, split restore | Same hot files as #13; regenerate schema |
| 6 | #7 core, with Pattern 3 fix and reset protection | Foundation for both connectors |
| 7 | #9 Online, plus sandbox proof | Owner order: Online first |
| 8 | #11 Desktop, plus sample company file proof | Depends on #9; needs a Windows QuickBooks install |
| 9 | #5, #15, #4, #1 | Reports and checks; only routes and locales shared. #5 last can show sync state |
| 10 | Period reconciliation (Pattern 4), links between #5, #13 and sync | New work |
| any | #10 hooks | Conflicting; independent of app code |
| never | #3 IIF export | Held by owner decision (`PROJECT.md`) |

Steps 6-8 can be hardened on their branches while 3-5 merge. Sandbox testing needs only the branch, so start it early: it is the largest unknown and may change the core.

### After the upstream sync, audit these

- #13 records changes through callbacks. Upstream added `update_all` writes around exclusion marks in `entry.rb`/`transaction.rb`; check each new bulk write path and any new entry-writing job includes `LedgerAttributed` or records explicitly.
- #7 planner depends on `excluding_pending`, split and transfer semantics; re-run its tests against upstream's new pending re-activation and exclusion behavior.

## Scaling Considerations

Single set of books, so user count is not the axis. Volume per period is.

| Concern | Limit in the PRs or vendor | Action |
|---------|----------------------------|--------|
| Backlog after connect | 200 postings per Online run, 100 per Desktop session | Fine; follow-up job drains Online |
| Planner cost | Loads all unclaimed entries since start date on each call, and `each_posting` re-plans each entry before claiming it | Measure with a few thousand entries before optimizing |
| Online rate limit | 500 requests per minute per company | 429 already postpones using `retry-after` |
| Desktop answer size | 5 MB cap (PR #11 body) | Narrow the lookup date window if it trips |

## Anti-Patterns

### Freeing a claim on an ambiguous outcome
**Instead:** park and ask. A late entry is recoverable, a duplicate corrupts the books.

### Rebuilding the request on retry
**Why wrong:** breaks `requestid` replay and qbXML checksum recovery.
**Instead:** resend the stored body (`request_body || new`).

### Restoring a database backup with sending on
**Why wrong:** claims made after the backup are gone and `request_id` is random, so lookups cannot find the earlier sends.
**Instead:** after any restore, pause sending and reconcile the period first. Add this to `docs/providers/quickbooks.md`.

### Treating mocked tests as proof
PR #9 and #11 bodies state nothing was tested against QuickBooks. Fixtures were written from documentation.

## Integration Points

### External Services

| Service | Pattern | Gotchas |
|---------|---------|---------|
| QuickBooks Online | Push, REST, OAuth2 with per-member app keys | HTTP 200 can carry a `Fault` (handled); refresh under row lock (handled); 5-year refresh token cap, so reconnect must stay easy |
| QuickBooks Desktop | Pull, SOAP from Web Connector | Public endpoint; CSRF and session auth skipped, so throttling and XML hardening in PR #11 are security-critical |

### Internal Boundaries

| Boundary | Communication | Notes |
|----------|---------------|-------|
| Outbound -> ledger models | Read only | |
| Connector -> Outbox | Method calls | Single owner of state |
| QuickBooks -> Sync framework | `Syncable` | Gives locking, scheduling; also reset wipe |
| Ledger models -> LedgerChange | ActiveRecord callbacks | Bulk writes bypass them |

## Gaps

- Whether any install has already run the PR migrations (decides retimestamping and in-place migration edits).
- How long Intuit keeps a `requestid`, and how QuickBooks Desktop retains message set state across restarts. Test both.
- The repo's allowed merge methods were not checked.
- Upstream `entry.rb` changes were sampled by symbol names, not reviewed line by line.
- #1-#6, #8, #10, #12, #14-#17 were placed by file lists only; their diffs were not read.

## Sources

- PRs finedesignz/sure #7, #9, #11, #13 (body, file list, diff); file lists of all 17
- `app/models/sync.rb`, `app/models/concerns/syncable.rb`, `app/jobs/sync_job.rb`, `app/models/family/syncer.rb`, `.planning/codebase/ARCHITECTURE.md`, `.planning/PROJECT.md`
- Intuit field definitions (request IDs, DocNumber): https://static.developer.intuit.com/output_html/qbo/docs/learn/learn-basic-field-definitions.html
- Intuit Desktop SDK error recovery: https://static.developer.intuit.com/output_html/qbdesktop/docs/develop/exploring-the-quickbooks-desktop-sdk/error-recovery.html
- Limits and metering (third-party summary of Intuit pages, LOW-MEDIUM): https://zeroic.in/blog/quickbooks-api-integration

---
*Architecture research for: QuickBooks outbound sync and books close in the Sure fork*
*Researched: 2026-12-28*
