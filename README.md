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

## Option 2: stored values, config-driven
`sql/02_stored_formulas.sql` is a small engine; `sql/03_demo_config.sql` is the config for
this org. Formulas are rows in `formula_calc.formula_def`, and `formula_calc.install('<obj>')`
builds the `formula_calc.<obj>_formula` table and the triggers. Run 02, then 03.

| Formula type | What recalculates it |
|---|---|
| Same-object | Trigger on the object's own table |
| Cross-object (parent, or several levels) | Triggers on every joined table, e.g. an account change updates all its contacts |
| Time-dependent | `formula_calc.refresh_time_formulas()` on a schedule |

### Add a formula
```sql
-- 1. joins/aliases (only if it reads another object). r = the row itself.
update formula_calc.formula_object set joins = joins || ' left join salesforce.account g on g.sfid = p.parentid' where obj = 'contact';
insert into formula_calc.formula_dep values ('contact', 'g', 'account');   -- alias, table
-- 2. the formula: Postgres type + SQL expression over the aliases
insert into formula_calc.formula_def values ('contact', 'grand_name_f__c', 'varchar(1300)', 'upper(g.name)', false);
-- 3. rebuild table, triggers and values
select formula_calc.install('contact');
```
Set the last `formula_def` value to `true` for `TODAY()`/`NOW()` formulas.

Schedule the time refresh, e.g. Heroku Scheduler every 10 minutes:
`psql "$DATABASE_URL" -c "select formula_calc.refresh_time_formulas()"`
(`scripts/refresh.sh <heroku-app>` runs it by hand). Time values are only as fresh as
the schedule. `formula_calc.rebuild_all()` backfills or repairs.

The triggers only write to `formula_calc` tables, never to the Heroku Connect tables, so
nothing syncs back to Salesforce. Pick Option 1 (views) for always-fresh values, Option 2
for stored, indexable columns.

Tested (in rolled-back transactions): parent rename, moving a contact to another account,
deleting a contact, inserting a new account and contact, a two-level join, and the time refresh.
Not tested against a live Heroku Connect sync; the triggers fire for any session that
writes the tables, but a session using `session_replication_role = replica` would skip them.
Not supported: formulas that read child records (roll-ups). They would need a different trigger design.

## Option 3: Salesforce scheduled Apex (Option B in the draft)
For formulas that must come from Salesforce itself. `salesforce/` is an SFDX project with:
- `Formula_Sync_Touch__c`: a DateTime field on Contact (plus the `Formula_Sync_Touch` permission set).
- `FormulaSyncTouchBatch`: a batch and schedulable class that writes the current time to that field.
  The write bumps `SystemModstamp`, so Heroku Connect re-syncs the record with fresh formula values.
  The touch field does not need to be mapped.

```
cd salesforce
sf project deploy start -o <org> --test-level RunSpecifiedTests --tests FormulaSyncTouchBatchTest
```
Then in anonymous Apex, daily at 01:00, only recent contacts:
```apex
FormulaSyncTouchBatch.schedule('Contact', 'CreatedDate = LAST_N_DAYS:90', 'Formula_Sync_Touch__c', '0 0 1 * * ?');
```
The same class works for other objects: pass the object name and a touch field on it.
Costs: one DML per touched record, Contact triggers and flows run on each touch, and Heroku
Connect syncs every touched record. Values are only as fresh as the schedule (daily is enough
for `TODAY()` formulas; `NOW()` formulas in minutes are not practical this way).

## Option 4: calculation service (Metadata API + get formula fields + calculate)
`service/` reads the formula definitions from Salesforce (Metadata API), then calculates them in
Postgres on request, so any formula is handled from its definition instead of hand-written SQL.
See [service/README.md](service/README.md) and the [sample output](docs/service-sample-output.md). On the demo org its `/verify` call flagged the renamed
account's stale cross-object value and the stale time-dependent values.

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
