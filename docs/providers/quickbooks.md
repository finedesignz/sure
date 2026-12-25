# QuickBooks Online

Sure can send a member's settled transactions to a QuickBooks Online company.
It is one-way: Sure creates accounts and transactions and never changes or
deletes anything there. The page is **Settings > QuickBooks**, for admins who
turned on preview features.

> Built and tested against Intuit's documented requests and responses only. It
> has not been run against a real company, nor against an Intuit test company.

## Set up an installation

1. Create an app at [developer.intuit.com](https://developer.intuit.com) with the
   *Accounting* scope (`com.intuit.quickbooks.accounting`).
2. Add `https://<your host>/quickbooks_connection/callback` as a redirect URI.
3. Set the app's keys:

| Variable | Meaning |
| --- | --- |
| `QUICKBOOKS_CLIENT_ID`, `QUICKBOOKS_CLIENT_SECRET` | The app's keys |
| `QUICKBOOKS_ENVIRONMENT` | `production` for real companies. Anything else means Intuit's sandbox, which has its own keys. |

## What is sent

[`Quickbooks::Ledger`](../../app/models/quickbooks/ledger.rb) decides what counts:
transactions of the chosen cash and card accounts, posted by the bank, not
excluded, in the family's currency and dated from the first day up to today. The
parts of a split are sent, its parent is not. Trades, valuations and opening
balances are not sent.

| In Sure | In QuickBooks |
| --- | --- |
| Money out of a cash account | Expense (`Purchase`, `Cash`) |
| Money into a cash account | `Deposit` |
| Card charge, card refund | `Purchase`, `CreditCard`, with `Credit` for a refund |
| Transfer between two cash accounts | `Transfer` |
| Card payment, or a transfer with any other account | `JournalEntry` |

A confirmed transfer is booked once. The other side is named only if the member
can open that account; otherwise it goes to a `Transfers` clearing account.

These wait until someone decides, because what was sent is not edited later:
transfer matches nobody confirmed, and transactions without a category (unless
the connection sends them to `Uncategorized Expense` and `Uncategorized Income`).

[`Quickbooks::Chart`](../../app/models/quickbooks/chart.rb) maps accounts and
categories: the user's pick, then an account of the same name and a fitting type,
then a new one. The choice is stored, so a rename on either side changes nothing.

## Never twice

- Each entry has one [`QuickbooksPosting`](../../app/models/quickbooks_posting.rb),
  saved with its request id and exact body *before* the request goes out.
- If the answer is lost, the next run first looks for the transaction by date and
  by the `[Sure xxxxxxxx]` mark that ends every note. Only if it is not there is
  the same request sent again, with the same `requestid`, for which QuickBooks
  returns its first result.
- A refused request created nothing, so the entry is built anew with a new id.
- A posting also records the money it covers, one leg per Sure entry.
  [`Quickbooks::Booked`](../../app/models/quickbooks/booked.rb) holds back a line
  whose money is already covered: by the other leg of a transfer matched or
  unmatched since, by a transaction split, split again or unsplit since, or by a
  sent entry since deleted, when another of the same date and amount appears. If
  that one also has the same name, it takes over the posting, so an account
  imported again is not sent again. A different transaction that happens to share
  date and amount with a deleted one is held back too; enter it in QuickBooks by
  hand.
- An entry that no longer matches what was sent is listed under *Changed since
  they were sent*, to be corrected in QuickBooks and then marked as corrected.
- Disconnecting drops the tokens but keeps the postings. Another company can be
  connected only while nothing was sent.

## Who

There is one connection per family. It sends the accounts chosen by the admin who
connected it, read through that admin's current access, and stops when they are no
longer an admin with preview features on. Every admin sees its state and can
disconnect it; whoever connects next starts with their own choice of accounts.
Transactions are listed only to members who can open their account, and an account
the connecting admin cannot open is never named in QuickBooks.

## Runs

With *Send now*, which starts it, and from then on every night
(`send_to_quickbooks` in `config/schedule.yml`).
Runs are ordinary `Sync` records, so two never overlap, and their counts are the
log on the page. A run that stops, for an outage or Intuit's limits (10 requests
a second, 500 a minute per company), continues with the next one.
