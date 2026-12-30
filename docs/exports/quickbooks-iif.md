# QuickBooks IIF export

`GET /iif_export` downloads a QuickBooks Desktop IIF file of the signed-in
member's transactions. It is built by [`IifExport`](../../app/models/iif_export.rb).

| Param | Meaning |
| --- | --- |
| `start_date`, `end_date` | ISO dates, inclusive. Default: January 1 of this year to today. An end before the start returns 422. |
| `account_ids[]` | Limit to these accounts. Accounts the member cannot access are never exported. |

## What is exported

- Depository and credit card accounts the member can access, that are not
  pending deletion and are not excluded from reports, in the family currency. Entries in
  another currency are skipped; their count is in the `X-Skipped-Foreign-Currency`
  response header.
- Posted, non-excluded transactions. Pending entries and split parents are left
  out; the parts of a split are exported individually.
- Each transaction is one `TRNS` line on its Sure account and one `SPL` line on
  its category (`Uncategorized Expense` / `Uncategorized Income` when it has
  none, `Parent:Child` for subcategories). Amounts are exact to the cent and
  every transaction sums to zero.
- A confirmed transfer between two exported accounts is booked once, from its
  outflow leg and on that leg's date, as a `GENERAL JOURNAL`, even when the
  legs fall in different exports. If only one side is exported, that side books
  it against the other account's name, or against a `Transfers` clearing account
  when the member cannot open the other account. A pending transfer suggestion
  is exported as two ordinary transactions.
- Transaction types: `CHECK` and `DEPOSIT` for bank accounts, `CREDIT CARD` for
  card charges, `GENERAL JOURNAL` for card payments and refunds and transfers.

## Import notes

- An `!ACCNT` block defines every account and category used, so QuickBooks can
  create the ones it does not have yet. Names follow Sure; `:` in a name becomes
  `-`, since IIF reads it as a parent/child separator. QuickBooks keeps accounts
  and categories in one chart, so every name is allocated once, case-insensitively,
  in creation order. `Uncategorized Expense`, `Uncategorized Income` and
  `Transfers` are reserved. The first holder of a name keeps it; a later account
  gets a short id suffix, and a later category gets ` (Category)` or a suffix.
  Names depend only on the family's accounts and categories, so they stay stable
  between exports. A parent category, and every sub-account under it, is an expense if any child is.
- A transfer's memo is the transfer entry's own name, which Sure generates from
  the other account's name. The member can already see it on their own entry.
- A transfer is booked on its outflow leg's date. Exporting only the period
  that holds the inflow leg does not include it, so import consecutive periods.
- IIF has no duplicate detection. Import a date range once, or import into a
  copy of the company file first.
