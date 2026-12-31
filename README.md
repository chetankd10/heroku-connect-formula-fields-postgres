# Heroku Connect formula fields

Keep Salesforce formula-field values correct in the Postgres database that Heroku Connect syncs into.

This repo contains four ways to do it, from a few SQL views to a service that reads the formula definitions from Salesforce and calculates them in Postgres. Each works on its own, so pick the one that fits.

## Contents
- [The problem](#the-problem)
- [Options at a glance](#options-at-a-glance)
- [Options compared in detail](#options-compared-in-detail)
- [Objects and columns used](#objects-and-columns-used)
- [Repo layout](#repo-layout)
- [Prerequisites](#prerequisites)
- [Option 1: views](#option-1-views-always-fresh-nothing-stored)
- [Option 2: stored tables](#option-2-stored-tables-triggers--scheduled-refresh)
- [Option 3: scheduled Apex](#option-3-scheduled-apex-in-salesforce)
- [Option 4: calculation service](#option-4-calculation-service-metadata-api--calculate)
- [Results on the demo org](#results-on-the-demo-org)
- [Load test](#load-test-1000-and-10000-contacts)
- [Live test in Salesforce](#live-test-1000-records-created-in-salesforce)
- [Limitations](#limitations)
- [Cleanup](#cleanup)
- [Troubleshooting](#troubleshooting)

## The problem
Heroku Connect decides what to sync by polling `SystemModstamp`. A formula field's value is computed when it is read, so it can change without the record's `SystemModstamp` moving. When that happens, Heroku Connect never picks up the new value and Postgres holds a stale one.

| Formula type | Example in the demo org | Why it goes stale |
|---|---|---|
| Cross-object | `Contact.Acct_Name_F__c` = `Account.Name` | Renaming the account doesn't touch the contact's `SystemModstamp`. |
| Same-object | `Account.Name_Len_F__c` = `LEN(Name)` | Usually syncs fine, because editing the record bumps `SystemModstamp`. |
| Time-dependent | `Contact.Age_Days_F__c` = `TODAY() - DATEVALUE(CreatedDate)` | Time passes but no record changes. |

**Reference:** Heroku documents the cross-object case in
[Cross-Object Formula and Roll-Up Summary Fields](https://devcenter.heroku.com/articles/heroku-connect-database-tables#cross-object-formula-and-roll-up-summary-fields).
It says that changes to a formula driven by a parent object don't update the child's `SystemModStamp`, so Heroku Connect doesn't synchronize the child. Its example is the one reproduced here: a `Contact` formula that reads `Account.Name`, where renaming the account never updates the stored contact value. The same page says roll-up summary fields do sync, eventually (Salesforce can take up to 30 minutes to calculate them), and links to Heroku's help article on [calculated fields that aren't syncing](https://help.heroku.com/0YVA2DRW/why-are-calculated-fields-not-syncable-in-heroku-connect). The live test below reproduced the cross-object behaviour with a real Salesforce change.

The demo org's fourth formula, `Contact.Mins_Since_Created_F__c` = `ROUND((NOW() - CreatedDate) * 1440, 0)`, is time-dependent as well.

## Options at a glance
The options are numbered 1 to 4 here. They are not the A to G options in the draft document `Heroku-Connect-Formula-Field-Sync-Options.md`. Option 3 is that draft's Option B; Options 1, 2 and 4 are its Option C (calculate downstream).

| | Where the value is calculated | Fresh when | Stored? | Changes in Salesforce | Best for |
|---|---|---|---|---|---|
| 1. Views | Postgres, per query | Always | No | None | Reading values, reports, quick fix |
| 2. Stored tables | Postgres, via triggers | On every write, plus your schedule for time formulas | Yes, indexable | None | Apps that need real, indexed columns |
| 3. Scheduled Apex | Salesforce | At each run of the job | Yes, in the synced columns | New field, 2 classes | Values that must come from Salesforce itself |
| 4. Service | Postgres, from the Salesforce formula text | Per request | No (returned by the API) | None | Many formulas, or formulas that change often |

```mermaid
flowchart LR
  SF[(Salesforce)] -- Heroku Connect sync --> PG[(Postgres: salesforce schema)]
  PG --> V[Option 1: views]
  PG --> T[Option 2: triggers + stored tables]
  PG --> S[Option 4: service]
  SF -- Metadata API: formula text --> S
  A[Option 3: scheduled Apex] -- touches records --> SF
```

## Options compared in detail
| | 1. Views | 2. Stored tables | 3. Scheduled Apex | 4. Service |
|---|---|---|---|---|
| **Files** | `sql/01_formula_views.sql` | `sql/02_stored_formulas.sql`, `03_demo_config.sql` | `salesforce/` | `service/` |
| **How it works** | Views recalculate each formula when read | Triggers keep result tables current; a scheduled function refreshes time formulas | A batch job updates a dummy field so `SystemModstamp` changes and Heroku Connect re-syncs the real value | Reads formula text from the Metadata API, compiles it to SQL, calculates from Postgres |
| **Where the result lives** | Nowhere; computed per query | `formula_calc.<object>_formula` tables | The normal synced `salesforce` columns | Returned by the API, not stored |
| **Main `salesforce.*` tables updated?** | No | No | Yes, by Heroku Connect's own sync | No |
| **Writes back to Salesforce?** | No | No | Only the dummy touch field | No |
| **Cross-object formulas** | Yes | Yes: a parent change updates every child at once | Yes, once the child is touched | Yes |
| **Same-object formulas** | Yes | Yes | Yes | Yes |
| **Time-dependent (`TODAY()`/`NOW()`)** | Yes, always current | Yes, via `refresh_time_formulas()` on a schedule | Yes, at each job run | Yes, calculated per request |
| **Freshness** | Always | On write, plus your refresh schedule | At each job run, plus the sync delay | Per request |
| **Adding a formula** | Edit the view SQL | Add a row to `formula_def` and call `install()` | Nothing, if the object is already covered by the job | None: definitions are read from Salesforce |
| **Indexable / joinable columns** | No (computed on read) | Yes | Yes | No |
| **Changes in Salesforce** | None | None | New field, permission set, 2 Apex classes | None (read-only API access) |
| **Extra infrastructure** | None | A scheduler for the refresh | None | A hosted Node service |
| **Cost and limits** | Query time grows with data | Extra storage and write cost on each update | Apex limits, API calls, extra sync traffic | One metadata sync a day; calculation reads Postgres only |
| **Not supported** | Formulas you haven't written by hand | Same | Nothing beyond Salesforce's own limits | Roll-ups, `IMAGE`, `VLOOKUP` and other unsupported functions are reported, not calculated |
| **Known caveat** | Minutes value isn't rounded like the org's formula | Same, plus the `fc_*` triggers are skipped by sessions using `session_replication_role = replica` | Not deployed; the dry-run deploy passed 2 of 4 tests | Hosting and auth for the service are yours to set up |
| **Test status** | Demo org, load tests (1000 / 10,000), live Salesforce test | Same | Dry run only | 10 unit tests, demo org, load tests, live Salesforce test |
| **Best for** | Reports and quick fixes | Apps that need real, indexed columns | Values that must come from Salesforce itself | Many formulas, or formulas that change often |

## Objects and columns used
What each option reads and what it writes. "Mapped tables" means the `salesforce.*` tables that Heroku Connect keeps in sync.

| | Reads | Writes |
|---|---|---|
| **1. Views** | `salesforce.account`: `sfid`, `name`, `isdeleted`. `salesforce.contact`: `sfid`, `lastname`, `accountid`, `createddate`, `isdeleted`, and the synced `acct_name_f__c`, `age_days_f__c`, `mins_since_created_f__c` (drift view only). | Nothing. It creates the views `formula_calc.account_calc`, `contact_calc` and `contact_drift`. |
| **2. Stored tables** | The mapped `account` and `contact` tables, plus the config tables `formula_object`, `formula_dep`, `formula_def`. | `formula_calc.account_formula` and `formula_calc.contact_formula`, each with `row_id`, `sfid`, `calculated_at` and one column per formula. Triggers on the mapped tables fire these writes. The mapped tables themselves are never changed. |
| **3. Scheduled Apex** | Records of the object you pass in, filtered by your `WHERE` clause. | The touch field you name (the repo includes `Contact.Formula_Sync_Touch__c`). That bumps `SystemModstamp`, so Heroku Connect re-syncs the record and updates the normal synced columns. |
| **4. Service** | The mapped tables for data. Salesforce's Metadata, Tooling and describe APIs for formula text and field relationships. | `formula_calc.sf_field` and `formula_calc.sf_formula` only. It writes nothing to the mapped tables and nothing to Salesforce. |

Formulas in the demo org:

| Formula | Object | Type | Source fields |
|---|---|---|---|
| `Acct_Name_F__c` | Contact | Cross-object | `Account.Name`, joined through `Contact.AccountId` |
| `Name_Len_F__c` | Account | Same-object | `Account.Name` |
| `Age_Days_F__c` | Contact | Time-dependent | `CreatedDate` and today's date |
| `Mins_Since_Created_F__c` | Contact | Time-dependent | `CreatedDate` and the current time |

Only Option 3 changes anything in Salesforce, and only the touch field. Nothing here writes to a formula field, which is read-only in Salesforce.

## Repo layout
```
sql/
  01_formula_views.sql      Option 1: views and the drift report
  02_stored_formulas.sql    Option 2: config-driven engine (tables, triggers, functions)
  03_demo_config.sql        Option 2: the four demo formulas
scripts/
  apply.sh <app>            Apply Option 1 to a Heroku app's database
  verify.sh <app>           Show stale values (Option 1)
  refresh.sh <app>          Recalculate time-dependent formulas (Option 2)
salesforce/                 Option 3: SFDX project (field, permission set, Apex)
service/                    Option 4: Node service (see service/README.md)
loadtest/                   Load tests: run.sh, seed/checks/cleanup.sql (Postgres-only); sf_pre.sql, sf_compare.sql (live Salesforce)
docs/
  sample-output.md          Output of scripts/verify.sh
  service-sample-output.md  Output of the service's APIs
```

## Prerequisites
- A Heroku app with Heroku Connect and Heroku Postgres, with the objects mapped (the demo uses Account and Contact).
- `heroku` and `psql` for Options 1 and 2. The scripts read `DATABASE_URL` from the app's config.
- `sf` (Salesforce CLI) and a logged-in org for Options 3 and 4.
- Node.js 20 or later for Option 4.

All SQL objects live in a new `formula_calc` schema. Nothing in this repo changes a Heroku Connect mapping or writes to a Heroku Connect table.

---

## Option 1: views (always fresh, nothing stored)
`sql/01_formula_views.sql` creates three views that recompute the formulas from base fields at query time:
- `formula_calc.account_calc`: same-object (`LEN(Name)`).
- `formula_calc.contact_calc`: cross-object (joins the contact to its account) and time-dependent (uses `now()`).
- `formula_calc.contact_drift`: the value Heroku Connect last synced next to the live value, so you can see what is stale.

```
scripts/apply.sh <heroku-app>     # create the views
scripts/verify.sh <heroku-app>    # show stale values
```
Read formula values from these views instead of the mapped formula columns. The Option 1 minutes value isn't rounded the way the org's formula rounds it.

## Option 2: stored tables (triggers + scheduled refresh)
Use this when you need real columns that can be indexed, joined or exported. Values are written to `formula_calc.<object>_formula` tables and kept current by triggers.

The engine is config-driven. Formulas are rows in `formula_calc.formula_def`, and `formula_calc.install('<object>')` builds the table, creates the triggers and backfills the values.

```
psql "$DATABASE_URL" -f sql/02_stored_formulas.sql -f sql/03_demo_config.sql
```

| Formula type | What recalculates it |
|---|---|
| Same-object | A trigger on the object's own table. |
| Cross-object (one parent or several levels) | Triggers on every joined table. An account change updates all of its contacts. |
| Time-dependent | `formula_calc.refresh_time_formulas()`, which you run on a schedule. |

Triggers created by the demo config:

| Trigger | On table | What it does |
|---|---|---|
| `fc_account_r` | `salesforce.account` | Recalculates that account's row (`Name_Len_F__c`); removes it on delete. |
| `fc_contact_r` | `salesforce.contact` | Recalculates that contact's row, including after a change of account; removes it on delete. |
| `fc_contact_p` | `salesforce.account` | Recalculates every contact of a changed account (cross-object). |

**Schedule the time refresh.** Without it, the time-dependent columns keep their last refreshed values. With Heroku Scheduler, run this every 10 minutes:
```
psql "$DATABASE_URL" -c "select formula_calc.refresh_time_formulas()"
```
`scripts/refresh.sh <heroku-app>` runs the same call by hand. `formula_calc.rebuild_all()` backfills or repairs everything.

**Add a formula**
```sql
-- 1. Joins and aliases, only if it reads another object. r = the row itself.
update formula_calc.formula_object
   set joins = joins || ' left join salesforce.account g on g.sfid = p.parentid' where obj = 'contact';
insert into formula_calc.formula_dep values ('contact', 'g', 'account');   -- alias, table
-- 2. The formula: Postgres type and a SQL expression over the aliases. Last value: true for TODAY()/NOW().
insert into formula_calc.formula_def values ('contact', 'grand_name_f__c', 'varchar(1300)', 'upper(g.name)', false);
-- 3. Rebuild the table, triggers and values.
select formula_calc.install('contact');
```

**Tested** in rolled-back transactions: a parent rename, moving a contact to another account, deleting a contact, inserting a new account and contact, a two-level join, and the time refresh. **Also tested** against a live Heroku Connect sync (see the live test below). The triggers fire for any session that writes the tables, but a session with `session_replication_role = replica` skips them.

If Heroku Connect rebuilds a table (for example after you recreate a mapping), the triggers on it can be lost. Run `select formula_calc.install('<object>')` again to restore them.

## Option 3: scheduled Apex in Salesforce
For formulas whose value must come from Salesforce itself. It is Option B in the draft document.

`salesforce/` is an SFDX project containing:
- `Formula_Sync_Touch__c`: a DateTime field on Contact, plus the `Formula_Sync_Touch` permission set.
- `FormulaSyncTouchBatch`: a batch and schedulable class that writes the current time to the touch field. That bumps `SystemModstamp`, so Heroku Connect re-syncs the record with fresh formula values. The touch field does not need to be mapped.
- `FormulaSyncTouchBatchTest`: four tests.

```
cd salesforce
sf project deploy start -o <org> --test-level RunSpecifiedTests --tests FormulaSyncTouchBatchTest
```
Schedule it from anonymous Apex, for example daily at 01:00 for contacts created in the last 90 days:
```apex
FormulaSyncTouchBatch.schedule('Contact', 'CreatedDate = LAST_N_DAYS:90', 'Formula_Sync_Touch__c', '0 0 1 * * ?');
```
The same class works for other objects: pass the object name and a touch field on it. A record that fails to update is logged and does not stop the rest of its batch.

**Status:** this option has been validated with a dry-run deploy only. It has not been deployed to an org. In the dry run, two of the four tests failed because the new field wasn't visible at test runtime, and a real deploy needs to confirm that.

**Costs:** one DML per touched record, Contact triggers and flows run on each touch, and Heroku Connect syncs every touched record. Values are only as fresh as the schedule. A daily run is enough for `TODAY()` formulas, but not for minute-level `NOW()` formulas.

## Option 4: calculation service (Metadata API + calculate)
`service/` follows the design shown in the Heroku calc-fields demo. The demo's own endpoints are not public, so this is an independent implementation of the same idea. Details are in [service/README.md](service/README.md); sample output is in [docs/service-sample-output.md](docs/service-sample-output.md).

1. **Metadata sync:** it reads the formula text from Salesforce (the Metadata API, through the Tooling API, with `describe` as a fallback) and stores the formulas and field relationships in Postgres. It runs at startup and every 24 hours, or on demand.
2. **Get formula fields:** lists an object's formulas, classifies each as self-reference, cross-object or time-dependent, and says whether it is supported.
3. **Calculate formulas:** compiles each Salesforce formula to SQL and calculates it in Postgres from the Heroku Connect data, next to the value that was synced.

After the sync, the calculation APIs read only Postgres. They make no Salesforce calls. Run a metadata sync again when a formula is added or changed in Salesforce.

```
cd service && npm install
DATABASE_URL=... SF_ORG=<sf cli alias> node src/server.js
curl 'localhost:3000/formula-fields?object=Contact'
curl -XPOST localhost:3000/calculate -d '{"object":"Contact","fields":["*"],"ids":["<contact sfid>"]}'
curl 'localhost:3000/verify?object=Contact'
npm test
```

| Call | Purpose |
|---|---|
| `POST /sync-metadata` | Refresh formulas and field metadata from Salesforce. |
| `GET /formula-fields?object=Contact` | Formula fields with their kind and support status (`&debug=true` adds SQL and tokens). |
| `POST /calculate` | Calculate chosen fields (`*` for all) for chosen record IDs. Supports `debug`, `limit` and `maxAgeMinutes` (lazy evaluation). |
| `GET /verify?object=Contact` | Calculate everything and report values that differ from what Heroku Connect synced. |

The service supports field and relationship references (including multiple hops), common operators and about 40 functions. Anything else, such as `IMAGE`, `HYPERLINK`, `VLOOKUP` or roll-ups, is reported as unsupported instead of guessed.

## Results on the demo org
| Formula type | Field | Result |
|---|---|---|
| Cross-object | `Contact.Acct_Name_F__c` | One contact was stale: synced "Pyramid Construction Inc.", live "Pyramid Construction RENAMED". |
| Same-object | `Account.Name_Len_F__c` | All 19 accounts matched; nothing was stale. |
| Time-dependent | `Contact.Mins_Since_Created_F__c` | All 41 contacts were stale. |
| Time-dependent | `Contact.Age_Days_F__c` | All 41 matched, because the value is a whole day. |

See [docs/sample-output.md](docs/sample-output.md) and [docs/service-sample-output.md](docs/service-sample-output.md) for the full output. The calculated values were checked against the synced values and the formula definitions. They were not compared with what Salesforce itself calculates for the same records.

## Load test (1000 and 10,000 contacts)
`loadtest/` inserts 100 accounts and 1000 contacts, checks every option against them, then removes them.
The rows are written the way Heroku Connect writes its own (`set xmlbinary = 'hex'`), so they are marked
synced and are not queued for write-back: nothing reaches Salesforce. Every 10th contact is seeded with a
stale account name, and the synced minutes values are 3 hours old. 20 accounts are then renamed.

| Check | Result |
|---|---|
| Seed 100 accounts + 1000 contacts with the Option 2 triggers running | About 3 seconds |
| Option 2 stored tables vs the base data (1041 contacts) | 0 wrong |
| Option 1 drift: stale account names / age days / minutes | 100 / 0 / 1000, as seeded |
| Rename 20 accounts: child contacts updated by the trigger | 200 of 200, 0 mismatches |
| `refresh_time_formulas()` over 1041 contacts | 1041 rows in one statement |
| Option 4 `/verify` on Contact (1041 records x 3 formulas) | 2.4 s |
| Option 4 `/calculate` for 1000 IDs x 3 formulas | 3.2 s |
| Option 4 results vs Option 2 stored tables | 0 differing rows |

Timings include about 250 ms of network round trip per statement. Run the whole test, cleanup included, with `loadtest/run.sh <heroku-app> <sf-cli-org-alias> [contacts] [accounts]`, for example `loadtest/run.sh my-app my-org 10000 1000`. It seeds, runs the SQL checks (`checks.sql`), starts the service and checks it, then removes the test rows even if a step fails.
At 10,000 contacts (1000 accounts, 200 renamed) every check also passed: stored tables 0 wrong, trigger updated 2000 of 2000 children in 1.0 s, time refresh of 10,041 rows in 0.4 s, service `/verify` in 4.2 s and `/calculate` for 10,000 IDs in 6.0 s, with 0 differences between the service and the stored tables. Details and the arithmetic behind the stale counts are in [loadtest/README.md](loadtest/README.md).
That test is Postgres-only (no live Heroku Connect sync); the section below is the live version.

## Live test: 1000 records created in Salesforce
This is the end-to-end version of the load test. The records are created in **Salesforce** (Bulk API), Heroku Connect syncs them down, and every approach is compared with **Salesforce's own formula values** (queried with `sf data query`). The org is a 5 MB dev edition, so this ran at 1000 contacts + 100 accounts, not 10,000.

| Step | Result |
|---|---|
| Bulk insert 100 accounts + 1000 contacts in Salesforce | Done in about 35 s, 0 failures |
| Heroku Connect sync into Postgres (demo plan) | All 1100 rows arrived after about 8 minutes |
| Option 2 stored tables vs the base data, right after the sync | 0 wrong of 1000 |
| Salesforce formula values vs the values Heroku Connect synced | 0 differences in account name and age days |
| Salesforce formula values vs Option 2 stored tables | 0 differences in account name and age days |
| Rename 20 accounts in Salesforce (Bulk upsert) | Reached Postgres after about 7.5 minutes |
| After the rename: Heroku Connect's `acct_name_f__c` on the 200 child contacts vs Salesforce | **200 stale**: the child contacts' `SystemModstamp` doesn't change, so Heroku Connect never re-syncs them |
| After the rename: Option 2 stored tables vs Salesforce | 0 differences (the trigger updated all 200 children when the account row arrived) |
| After the rename: Option 1 drift report | 200 stale children found |
| After the rename: Option 4 `/verify` on Contact | 201 stale on the cross-object formula (the 200 plus one stale demo contact), 0 on age days |
| Minutes formula | Always stale in synced data and gets stale in Postgres between refreshes; Option 2 refresh and Option 4 recalculate it. Postgres minutes are not rounded, so they can differ from Salesforce by about 1 |
| Cleanup | Records deleted in Salesforce (back to 41 contacts, 19 accounts); the delete then synced to Postgres |

So the stale cross-object problem is reproduced with a real Salesforce change and Heroku Connect's real sync, and Options 1, 2 and 4 each caught or fixed it. Sync latency here is the demo plan's polling interval; paid plans poll faster.

Scripts: `loadtest/sf_pre.sql` (checks right after the sync), `loadtest/sf_compare.sql` (compares a CSV of Salesforce formula values with Postgres). Steps to repeat it:
```bash
# 1. create the records (CSV of accounts with Customer_ID__c, then contacts that point at them)
sf data import bulk -o <org> -s Account -f accounts.csv --wait 10
sf data import bulk -o <org> -s Contact -f contacts.csv --wait 10
# 2. wait until the rows appear in Postgres, then check
psql "$DATABASE_URL" -f loadtest/sf_pre.sql
# 3. ask Salesforce for its own formula values and compare
sf data query -o <org> --result-format csv \
  -q "SELECT Id, Acct_Name_F__c, Age_Days_F__c, Mins_Since_Created_F__c FROM Contact WHERE LastName LIKE 'SFLoad%'" > sf_formulas.csv
psql "$DATABASE_URL" -v csv=$PWD/sf_formulas.csv -f loadtest/sf_compare.sql
# 4. rename some accounts in Salesforce, wait for the sync, run step 3 again
# 5. delete the records in Salesforce (sf data delete bulk)
```

## Limitations
- **Postgres only (Options 1, 2 and 4):** Salesforce screens and reports still show Salesforce's own value. If the value must be written back into Salesforce, use Option 3.
- **Your application has to read the new values:** the mapped formula columns stay stale. Read from the views, the stored tables or the service.
- **Formulas are re-implemented:** in Options 1 and 2 the SQL is written by hand and can drift from the Salesforce formula. Option 4 reads the formula text, so it follows changes after the next metadata sync.
- **Unsupported formulas:** roll-ups and formulas that read child records are not calculated by Options 2 and 4. Roll-up summary fields do sync through Heroku Connect on their own, eventually, so they don't need these options (see the Heroku reference above). Option 4 also rejects functions it doesn't translate, such as `IMAGE`.
- **Time zones:** Heroku Connect stores timestamps in UTC and the SQL uses UTC. Salesforce's `TODAY()` uses the user's time zone, so a day count can differ by one day near midnight.
- **Freshness depends on the sync:** a calculation can only use what Heroku Connect has already synced. A parent changed in Salesforce but not yet synced still shows the old value.
- **Time-dependent values:** they are only as fresh as the schedule in Options 2 and 3. Option 1 and Option 4 calculate at request time.
- **Credentials:** Option 4 uses your `sf` CLI login locally. A hosted service needs a token flow that stays valid, such as a connected-app JWT. Without `API_TOKEN` the service listens on localhost only.

## Cleanup
To remove everything this repo added to a database, drop the triggers first and then the schema:
```sql
drop trigger if exists fc_account_r on salesforce.account;
drop trigger if exists fc_contact_p on salesforce.account;
drop trigger if exists fc_contact_r on salesforce.contact;
drop schema formula_calc cascade;
```
For Option 3, delete the two Apex classes, the permission set and `Formula_Sync_Touch__c` from the org, and abort any scheduled job named "Formula sync touch - Contact".

## Troubleshooting
| Symptom | Cause and fix |
|---|---|
| A stored value doesn't update after a change | The triggers may be missing. Run `select formula_calc.install('<object>')`. |
| Time-dependent stored values are old | `refresh_time_formulas()` isn't scheduled, or the scheduler job failed. |
| The service reports "object is not synced to Postgres" | The object isn't mapped in Heroku Connect, or its table name differs. |
| `/formula-fields` returns nothing | Run `POST /sync-metadata`. Formulas are only stored after a sync. |
| Metadata sync fails | Check the Salesforce login (`sf org list`) or `SF_ACCESS_TOKEN` and `SF_INSTANCE_URL`. |
| A formula shows `supported: false` | It uses a function or relationship the compiler can't translate. The reason is in `unsupported`. |
| Option 3 dry-run tests fail on `Formula_Sync_Touch__c` | Deploy the field first, then run the tests. |

## License
MIT, see [LICENSE](LICENSE). This is a proof of concept tested on a demo org, provided as is.
