# Heroku Connect formula fields: Postgres-side solution

Heroku Connect only re-syncs a record when its `SystemModstamp` changes. Formula
fields can change without that happening, so the synced values go stale.

| Formula type | Why Heroku Connect misses it | Postgres solution |
|---|---|---|
| Cross-object (`Contact.acct_name_f__c` = `Account.Name`) | Parent changes don't touch the child's `SystemModstamp` | `LEFT JOIN` child to parent in a view |
| Same-object (`Account.name_len_f__c` = `LEN(Name)`) | Normally syncs fine; the view makes it independent of sync timing | Compute from the same row |
| Time-dependent (`TODAY()`, `NOW()`) | No record change, so no sync | Compute from `now()` at query time |

## How it works
`sql/01_formula_views.sql` creates a `formula_calc` schema (the Heroku Connect
`salesforce` schema is untouched) with:
- `formula_calc.account_calc`: same-object formula.
- `formula_calc.contact_calc`: cross-object and time-dependent formulas.
- `formula_calc.contact_drift`: synced value vs live value, to show what is stale.

Read formula values from these views instead of the mapped formula columns.
Views are computed per query, so there is nothing to refresh or schedule.

## Usage
```
scripts/apply.sh [app]    # default app: chetan-onb-heroku-connect
scripts/verify.sh [app]
```
On the demo app, `verify.sh` shows the contact whose account was renamed to
"Pyramid Construction RENAMED" still carries the old name in `acct_name_f__c`,
while `contact_calc` returns the new one.

## Sample output
See [docs/sample-output.md](docs/sample-output.md).

## Limits
- Formulas must be reproduced in SQL. Complex formulas (VLOOKUP, ISPICKVAL, rollups)
  need care, and drift if the Salesforce formula changes.
- Postgres only: Salesforce screens and reports still show Salesforce's own value.
- If the value must be written back into Salesforce, use a parent trigger or a
  scheduled job there instead.
- Heroku Connect stores timestamps in UTC; `TODAY()` in Salesforce uses the user's
  time zone, so `age_days` can differ by one day near midnight.
