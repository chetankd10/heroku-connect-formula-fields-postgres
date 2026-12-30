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
scripts/apply.sh <heroku-app>
scripts/verify.sh <heroku-app>
```
On the demo app, `verify.sh` shows the contact whose account was renamed to
"Pyramid Construction RENAMED" still carries the old name in `acct_name_f__c`,
while `contact_calc` returns the new one.

## Option 2: stored values, calculated in Postgres
`sql/02_stored_formulas.sql` writes the calculated values into real tables
(`formula_calc.account_formula`, `formula_calc.contact_formula`), so they can be
indexed, joined and exported. They stay current without Heroku Connect noticing:

| Formula type | What recalculates it |
|---|---|
| Same-object | Trigger on `salesforce.account` |
| Cross-object | The same account trigger updates every child contact when the parent name changes |
| Time-dependent | `formula_calc.refresh_time_formulas()`, run on a schedule |

Schedule it with Heroku Scheduler, for example every 10 minutes:
`psql "$DATABASE_URL" -c "select formula_calc.refresh_time_formulas()"`
(`scripts/refresh.sh <heroku-app>` runs it by hand). Time values are only as fresh
as the schedule. Use `formula_calc.rebuild_all()` to backfill or repair.

The triggers only write to the `formula_calc` tables, never to the Heroku Connect
tables, so nothing syncs back to Salesforce. Pick Option 1 (views) for always-fresh
values, Option 2 when you need stored, indexable columns.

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
