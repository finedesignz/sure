# QuickBooks sync

Sends a member's Sure transactions to one QuickBooks company. It is one-way:
Sure never reads transactions back, and never changes or deletes anything in
QuickBooks. The page is under **Settings → QuickBooks**, for admins who turned
on preview features.

## What is sent

- Bank and credit card accounts the member chose, that they can open and that
  reports include, in the company's home currency. Accounts start switched off,
  and nothing is sent until the member switches on sending. It stops when they are no
  longer an admin or turn preview features off.
- Posted, non-excluded transactions from the connection's start date on. It
  defaults to the day of connecting, so a company with existing books gets
  nothing twice.
- A confirmed transfer between two chosen accounts once, dated on the leg the
  money left. Any other confirmed transfer, and a card payment without a match,
  is posted one leg at a time against a `Transfers` clearing account, where the
  legs cancel out. A leg matched after the other was sent, say as an expense, is
  posted to that same place, so it cancels out there.
- The parts of a split transaction, not the whole.
- Each transaction's name as the memo. Sure names a transfer after its other
  account; if the sender can't open that account, the memo says "Transfer".

[`QuickbooksItem::Planner`](../../app/models/quickbooks_item/planner.rb) holds
back what is likely to change, because a sent transaction can't be taken back:

| Waits for | Until |
| --- | --- |
| Settling | A day after Sure first saw it, so imports, transfer matching and rules have run |
| Transfer to review | The suggested transfer is confirmed or rejected |
| Category | It has one, unless "Send transactions without a category" is on |
| Currency | Never sent: it is not in the company's home currency |
| Split | Never sent: QuickBooks already holds this money under a different split |
| Transfer changed | Never sent: its other leg was edited since it was sent, or sent as part of a different transfer |
| Transfer unconfirmed | QuickBooks confirms the other leg, which may still be refused |
| Transfer refused | QuickBooks took the other leg after all: it was refused, so there is nothing to cancel out |
| Sent elsewhere | Never sent: it, or the other leg of its transfer, looks like one another connection sent to this company |
| Account problem | QuickBooks can use the account it posts to. Checked again after a day, after a rename, or when the member presses Sync |

A sent transaction that is later edited, excluded or deleted in Sure, or whose
transfer is undone, is listed
under "Changed after sending" for the member to correct in QuickBooks.

## Where things go

[`QuickbooksItem::ChartOfAccounts`](../../app/models/quickbooks_item/chart_of_accounts.rb)
gives every account and category a QuickBooks account name once and stores it as
a `QuickbooksMapping`, so a rename in Sure doesn't start a second account. A category
is an income account if nothing was ever spent in it, else an expense account, and
stays one: refunds and later spending post to the same account. The
member can point a mapping at an account QuickBooks already has.

## Nothing is posted twice

[`QuickbooksItem::Outbox`](../../app/models/quickbooks_item/outbox.rb) is the only
way to send. An edition must keep to this order:

1. `each_posting(limit:)` plans each transaction again and claims it when it is
   reached. A claim that never left Sure is released (`release_unsent!`) and
   planned afresh.
   `quickbooks_posting_entries` has
   a unique index on connection and entry, so an entry has at most one posting.
2. `attempt!(posting, body)` saves the exact request before it leaves, and
   returns what to send: on a repeat, the body saved the first time. It raises
   `RecordNotFound` when the entry was edited, or is no longer sent, since the claim.
3. Then exactly one of:
   - `confirm!` when QuickBooks says it stored it;
   - `reject!` **only** when QuickBooks says it stored nothing;
   - `refused_repeat!` when QuickBooks refuses a request that was sent before.
     The first sending may be stored all the same, so the posting keeps its
     claims, is not repeated on its own again and waits for the member;
   - `postpone!` for anything else, including no answer. The same request is
     repeated under the same `request_id`, with growing delays, up to
     `MAX_ATTEMPTS`.

Before a repeat, call `attempt!`, so looking counts as one, then look for the record in QuickBooks. Not finding it is no proof: its
mark can be edited. So ask `may_repeat?` right before sending again. It says no, and
leaves the posting to the member, when QuickBooks holds a record that looks like it,
when the transaction was since deleted, excluded or split in Sure, when three
days have passed, or when a repeat was refused. The member then says
that it is there (`settle!`), or has it sent once more (`retry!`).

While an account is switched off, its unanswered postings are parked. A parked
posting whose account is switched on again within the three days is repeated
without asking; after that the member decides.

Whether QuickBooks may hold a posting is `handed_over?`, never the attempt count,
which a manual retry resets. Only a posting that wasn't handed over may be refused
or dropped on Sure's side. An account QuickBooks can't use is `hold!`, which keeps
back everything that posts to it, not `reject!`. An unanswered posting left to the
member is `park!`ed: neither repeated nor refused.

An account that is deleted and imported again comes back with new entry ids.
[`ReturnedEntries`](../../app/models/quickbooks_item/returned_entries.rb) matches its
transactions to the sent ones whose entries are gone, and `relink_returned_entries!`
passes the claims on. The page lists them, with a way to send one after all.

Whether an entry was sent is asked of the company (`company_posting_entries`), not
of one connection row. An entry that seems to be one another connection sent, back under
a new id, is held back.

Disconnecting keeps the connection row and its postings, and reconnecting the
same company (`company_key`) must reuse that row. Resetting the family's financial
data deletes both. A connection follows its member to another family. Once its
member is gone, another admin who connects the company adopts it, paused.

## QuickBooks Online

[`Provider::QuickbooksOnline`](../../app/models/provider/quickbooks_online.rb) is the
API client, [`QuickbooksItem::Online`](../../app/models/quickbooks_item/online.rb)
holds the sign-in and [`OnlineCourier`](../../app/models/quickbooks_item/online_courier.rb)
sends.

**Setup.** Create an app at [developer.intuit.com](https://developer.intuit.com/) with
the accounting scope, add the callback address the page shows to its redirect
URIs, and enter its Client ID and secret. Intuit gives an app separate keys for
test companies (sandbox) and live ones, and approves live keys only after a
questionnaire. Live callback addresses must be https.

**Records.** An expense, card charge or card refund becomes a `Purchase`, money in
becomes a `Deposit`, and a transfer between bank accounts a `Transfer`. A transfer
that touches a credit card becomes a `JournalEntry`, because Intuit documents
`Transfer` for asset accounts only.

**Duplicates.** Every create carries the posting's `request_id` as Intuit's
`requestid`, which makes it return its first response to a repeat. Intuit doesn't
publish how long it remembers one, so before repeating a request the courier also
looks for the record: by `DocNumber`, or for a deposit or transfer, a month around its date, by the
`[Sure <id>]` tag in its note. An unmarked record of the same kind, day
and amount might be it, edited, so then the member decides. Only a `ValidationFault` answer to a
create, or closed books before one, rejects a posting, and only at the first
sending: refusing a repeat leaves it to the member. Timeouts, 5xx, 401, 403 and
429 leave it unanswered.

**Accounts.** A mapping's account is matched by full name, inactive ones included,
and created when missing. A category may point at any account that isn't a bank,
credit card, receivable or payable account; the Transfers account also can't be
an income or expense one. An account that is inactive, of the
wrong type or currency, or can't be created holds what posts to it, not the rest. When a create is
refused because an account is gone, both of its accounts are looked up again.

**Tested** against responses written from Intuit's documentation, not against a
sandbox or live company. Check these in a sandbox first: a journal entry for a card
payment, a card refund, a deposit against an expense account, and creating a
credit card account without a subtype.

## Adding an edition

- An edition Sure pushes to registers a class in `QuickbooksItem::COURIERS`. The
  sync calls its `deliver`, then schedules a follow-up while work is left.
- An edition that asks Sure for work instead has no courier and uses the outbox
  directly.
- Add it to `QuickbooksItem::CONNECTABLE_EDITIONS` and provide the partial
  `quickbooks_items/_connect_<edition>`.
