# QuickBooks sync

Sends a member's Sure transactions to one QuickBooks company. It is one-way:
Sure never reads transactions back, and never changes or deletes anything in
QuickBooks. The page is under **Settings → QuickBooks**, for admins who turned
on preview features.

## What is sent

- Bank and credit card accounts the member chose, that they can open and that
  reports include, in the company's home currency. Accounts start switched off,
  and nothing is sent until the member switches on sending.
- Posted, non-excluded transactions from the connection's start date on. It
  defaults to the day of connecting, so a company with existing books gets
  nothing twice.
- A confirmed transfer between two chosen accounts once, dated on the leg the
  money left. Any other confirmed transfer, and a card payment without a match,
  is posted one leg at a time against a `Transfers` clearing account, where the
  legs cancel out. A leg matched after the other was sent, say as an expense, is
  posted to that same place, so it cancels out there.
- The parts of a split transaction, not the whole.

[`QuickbooksItem::Planner`](../../app/models/quickbooks_item/planner.rb) holds
back what is likely to change, because a sent transaction can't be taken back:

| Waits for | Until |
| --- | --- |
| Settling | A day after Sure first saw it, so imports, transfer matching and rules have run |
| Transfer to review | The suggested transfer is confirmed or rejected |
| Category | It has one, unless "Send transactions without a category" is on |
| Currency | Never sent: it is not in the company's home currency |
| Split | Never sent: QuickBooks already holds this money under a different split |
| Transfer changed | Never sent: its other leg was sent as part of a different transfer |
| Account problem | QuickBooks can use the account it posts to. Checked again after a day, after a rename, or when the member presses Sync |

A sent transaction that is later edited, excluded or deleted in Sure, or whose
transfer is undone, is listed
under "Changed after sending" for the member to correct in QuickBooks.

## Where things go

[`QuickbooksItem::ChartOfAccounts`](../../app/models/quickbooks_item/chart_of_accounts.rb)
gives every account and category a QuickBooks account name once and stores it as
a `QuickbooksMapping`, so a rename in Sure doesn't start a second account. The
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
   returns what to send: on a repeat, the body saved the first time.
3. Then exactly one of:
   - `confirm!` when QuickBooks says it stored it;
   - `reject!` **only** when QuickBooks says it stored nothing;
   - `release!` likewise, when the reason passes on its own, such as a record
     someone has open. What posts to the same account waits for the next run;
   - `postpone!` for anything else, including no answer. The same request is
     repeated under the same `request_id`, with growing delays, up to
     `MAX_ATTEMPTS`.

Whether QuickBooks may hold a posting is `handed_over?`, never the attempt count,
which a manual retry resets. Only a posting that wasn't handed over may be refused
or dropped on Sure's side. An account QuickBooks can't use is `hold!`, which keeps
back everything that posts to it, not `reject!`. An unanswered posting whose
account was switched off is `park!`ed: neither repeated nor refused.

An account that is deleted and imported again comes back with new entry ids.
[`ReturnedEntries`](../../app/models/quickbooks_item/returned_entries.rb) matches its
transactions to the sent ones whose entries are gone, and `relink_returned_entries!`
passes the claims on. The page lists them, with a way to send one after all.

Whether an entry was sent is asked of the company (`company_posting_entries`), not
of one connection row.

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
looks for the record: by `DocNumber`, or for a deposit or transfer by date and the
`[Sure <id>]` tag at the end of its note. Only a `ValidationFault` answer to a
create rejects a posting. Timeouts, 5xx, 401, 403 and 429 leave it unanswered.

**Accounts.** A mapping's account is matched by full name, inactive ones included,
and created when missing. A category may point at any account that isn't a bank,
credit card, receivable or payable account. An account that is inactive, of the
wrong type or can't be created holds what posts to it, not the rest.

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
moment, so the member can choose accounts before the first run.

| Part | Does |
| --- | --- |
| [`QuickbooksWebConnectorController`](../../app/controllers/quickbooks_web_connector_controller.rb) | `/quickbooks/web_connector`: SOAP in and out, the service description on `GET` |
| [`Desktop::WebService`](../../app/models/quickbooks_item/desktop/web_service.rb) | The operations: sign-in, next request, answer, closing |
| [`QuickbooksWebConnectorSession`](../../app/models/quickbooks_web_connector_session.rb) | One run, stored so that any web process can go on with it; one per connection |
| [`Desktop::Conversation`](../../app/models/quickbooks_item/desktop/conversation.rb) | What to ask next, and what an answer means for the outbox |
| [`Desktop::Accounts`](../../app/models/quickbooks_item/desktop/accounts.rb) | Finds or adds the accounts of a posting |
| [`Desktop::Qbxml`](../../app/models/quickbooks_item/desktop/qbxml.rb), [`Desktop::Answer`](../../app/models/quickbooks_item/desktop/answer.rb) | Write requests, read answers |

### Rules it keeps to

- **The right company.** The first company file a connection reaches is its own.
  Later, two of these must match: the company name, the file path, and the FileID
  the Web Connector stamped into the file. Two connections of a family can't
  share a company. Connecting one again picks up its earlier connection, paused,
  if that is the member's own and disconnected, or its member is gone.
- **One posting per message set**, with `request_id` as `newMessageSetID`.
  QuickBooks repeats its stored answer when it gets the same one again, possibly
  without the transaction, so a sent posting may lack a `remote_id`. The next new
  posting names the last answered one as `oldMessageSetID`, which lets QuickBooks
  forget it.
- **Nothing overtakes an unanswered posting.** Until it is due again, a run has
  nothing to do. Once it is out of attempts, it no longer holds up the rest.
- **What an answer means.** Status 0 confirms. A status in the 3000s, or HRESULT
  `0x80040400` (unreadable request), means nothing was stored. Records in use
  (3175, 3176) and missing permissions (3260, 3261, 3263) hold back that category
  until the next run. Everything else, including 3231 and message set errors such as
  9001, is open, so the same bytes are sent again.
- **Accounts** are looked up by name before anything is added. A bank or card must
  be that type; a category may be any type except bank, card, receivable, payable
  and non-posting. An account that is inactive, unfit or can't be added holds
  back what posts to it, and the rest goes on.
- **Closing date.** A posting on or before it is rejected unsent.
- **Kinds.** `expense` is a check with a blank number, `deposit` a deposit,
  `charge` and `card_credit` their credit card forms. `transfer` is a transfer
  between two bank accounts and a journal entry otherwise. The payee goes in the
  memo, because QuickBooks only takes payees already on its lists.
- **Home currency** is read from a company with several currencies; otherwise it is
  the family's.
