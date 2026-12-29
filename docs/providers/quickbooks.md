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
   - `release!` likewise, when the reason passes on its own, such as a record
     someone has open. What posts to the same account waits for the next run;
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

## QuickBooks Desktop

Desktop has no online API. Intuit's
[QuickBooks Web Connector](https://developer.intuit.com/app/developer/qbdesktop/docs/get-started/get-started-with-quickbooks-web-connector)
runs next to it, calls Sure over HTTPS and passes qbXML on. It needs QuickBooks
Desktop 2014 or newer (qbXML 13.0) with the company file open.

> Tested only against the requests and answers Intuit documents, not against a
> real QuickBooks Desktop or Web Connector.

Setup: connect on the QuickBooks page, add the downloaded `.qwc` file to the Web
Connector, allow access in QuickBooks, then enter the password. Sure shows the
password once and stores a digest. The connection is `connected_at` from that
moment, so the member can choose accounts before the first run. Sending can be switched
on only after it, once the page shows the company and its currency.

| Part | Does |
| --- | --- |
| [`QuickbooksWebConnectorController`](../../app/controllers/quickbooks_web_connector_controller.rb) | `/quickbooks/web_connector`: SOAP in and out, the service description on `GET` |
| [`Desktop::WebService`](../../app/models/quickbooks_item/desktop/web_service.rb) | The operations: sign-in, next request, answer, closing |
| [`QuickbooksWebConnectorSession`](../../app/models/quickbooks_web_connector_session.rb) | One run, stored so that any web process can go on with it; one per connection |
| [`Desktop::Conversation`](../../app/models/quickbooks_item/desktop/conversation.rb) | What to ask next, and what an answer means for the outbox |
| [`Desktop::Accounts`](../../app/models/quickbooks_item/desktop/accounts.rb) | Finds or adds the accounts of a posting |
| [`Desktop::Qbxml`](../../app/models/quickbooks_item/desktop/qbxml.rb), [`Desktop::Answer`](../../app/models/quickbooks_item/desktop/answer.rb) | Write requests, read answers |

"Sync now" is missing for Desktop, because only the Web Connector can start a run.
The page offers "Check accounts again" instead when an account has a problem.

### Rules it keeps to

- **The right company.** `meet_company` is the only way to it. A connection writes
  to a file in the same place as before that also has the company's name or the
  FileID the Web Connector stamped into it for this connection. A file elsewhere
  may be moved or a copy, which look the same, so nothing is sent until the member
  confirms it on the page. A new connection refuses a company that shares its name,
  place or stamp with another connection of the family. Only when the place and
  one more match, and that connection is the member's own and disconnected or its
  member is gone, does the earlier one take over, paused.
- **One posting per message set**, with `request_id` as `newMessageSetID` and
  `requestID`. An answer that names another posting, or none, settles nothing.
- **Look first, then repeat.** QuickBooks answers a repeated message set from
  memory, but remembers only so many. So every memo ends in `[Sure <request_id>]`,
  and before a repeat Sure asks for the transactions of that type a month around
  its day, then for those entered or changed since the posting was made, whatever
  their date, 500 to a page (100 for journal entries). Tag found: confirmed. Not found: the same bytes go
  again, if `may_repeat?` says so. An unmarked transaction of that type, day and
  amount, or of that type and amount among those changed since, might be it,
  edited, so then the member decides. A parked posting lets
  later ones go on. Any other answer: nothing is sent. The next new posting names
  the last one that was settled at the first sending as `oldMessageSetID`, which
  lets QuickBooks forget it.
- **Nothing overtakes an unanswered posting.** Until it is due again, a run has
  nothing to do. Once it is out of attempts, it no longer holds up the rest.
- **What an answer means.** Status 0 confirms. A status in the 3000s, or HRESULT
  `0x80040400` (unreadable request) at the first sending, means nothing was stored.
  A 3000s status for a repeat says nothing about the first sending, so the member
  decides.
  Records in use (3175, 3176) hold back one of the two accounts for an hour, and
  missing permissions (3260, 3261, 3263) for a day, taking turns. Everything else,
  including 3231 and message set errors such as 9001, is open.
- **Accounts** are looked up by name before anything is added. A bank or card must
  be that type; a category may be any type except bank, card, receivable, payable
  and non-posting; the Transfers account also can't be an income, expense or cost
  of goods sold one. An account that is inactive, unfit or can't be added holds
  back what posts to it, and the rest goes on. So does a transfer whose two sides
  are one account in QuickBooks. Names are kept without emoji, as QuickBooks would.
- **Closing date.** A posting on or before it is rejected unsent. If the date can't
  be read, nothing is sent.
- **Kinds.** `expense` is a check with a blank number, `deposit` a deposit,
  `charge` and `card_credit` their credit card forms. `transfer` is a transfer
  between two bank accounts and a journal entry otherwise. The payee goes in the
  memo, because QuickBooks only takes payees already on its lists.
- **Home currency** is read from a company with several currencies. QuickBooks doesn't
  tell it for one with a single currency, so Sure takes the family's and the page asks
  the member to check it. It is stored then, so a later change in Sure doesn't move it.

A company with several currencies says which is its home currency. Any other
doesn't, so Sure takes the family's and the member can correct it under Settings.
