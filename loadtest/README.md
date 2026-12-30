# Load test: 1000 and 10,000 contacts

`seed.sql` inserts accounts (`LTA...`) and contacts (`LTC...`); size is set with `psql -v contacts=10000 -v accounts=1000` (default 1000 and 100) the way Heroku Connect itself writes
(`set xmlbinary = 'hex'`), so the rows are marked SYNCED and are **not** queued for write-back to Salesforce
(`_trigger_log` stayed at 0). `cleanup.sql` removes exactly those rows.

Seeded "synced" values: every 10th contact has a stale account name, and the minutes values are 3 hours old.

Run everything (seed, checks, service, cleanup) with:
```
loadtest/run.sh <heroku-app> <sf-cli-org-alias> [contacts=1000] [accounts=100]
```
`checks.sql` holds the SQL checks and prints the expected values next to the results. Cleanup runs on exit, even if a step fails.

Results (demo database, ~250 ms network round trip per statement):

| Check | Result |
|---|---|
| Seed 100 accounts + 1000 contacts with Option 2 triggers firing | 0.5 s + 2.2 s |
| Option 2 stored tables vs ground truth (1041 contacts) | 0 wrong |
| Option 1 drift: stale account names / age days / minutes | 100 / 0 / 1000 (as seeded) |
| Rename 20 accounts: children updated by trigger | 200 of 200 (plus the 1 existing renamed), 0 mismatches |
| `refresh_time_formulas()` over 1041 contacts | 1041 rows, one statement |
| Service `/verify` Contact (1041 x 3 formulas) | 2.4 s; stale 281 / 0 / 1041 |
| Service `/calculate` for 1000 ids x 3 formulas | 3.2 s; changed 280 / 0 / 1000 |
| Service results vs Option 2 stored tables | 0 differing rows |

Stale account names 281 = 1 existing + 100 seeded - 20 overlap + 200 renamed. After the test, both tables were back to 41 contacts and 19 accounts.

## 10,000 contacts (1000 accounts)
Same checks, 200 accounts renamed (2000 child contacts). Timings include about 250 ms network round trip per statement.

| Check | Result |
|---|---|
| Seed 1000 accounts + 10,000 contacts with the Option 2 triggers running | 2.4 s + 21 s |
| Option 2 stored tables vs the base data (10,041 contacts) | 0 wrong |
| Option 1 drift: stale account names / age days / minutes | 1000 / 0 / 10,000, as seeded |
| Rename 200 accounts: child contacts updated by the trigger | 2000 of 2000 (+1 existing), 0 mismatches, 1.0 s |
| `refresh_time_formulas()` over 10,041 contacts | 10,041 rows, 0.4 s |
| Service `/verify` Contact (10,041 records x 3 formulas) | 4.2 s; stale 2801 / 0 / 10,041 |
| Service `/calculate` for 10,000 IDs x 3 formulas (220 KB request) | 6.0 s; changed 2800 / 0 / 10,000 |
| Service results vs Option 2 stored tables | 0 differing rows |
| Service `/verify` Account | 200 stale lengths (the renamed accounts) |

Stale account names 2801 = 1 existing + 1000 seeded + 2000 renamed - 200 overlap. After the test the database was back to 41 contacts and 19 accounts, and no LoadTest contacts exist in the Salesforce org.
Raising the service's record cap from 5000 to 100,000 was needed for `/verify` to cover all 10,041 records.

## Live test: 1000 records created in Salesforce
See the [main README](../README.md#live-test-1000-records-created-in-salesforce). Scripts: `sf_pre.sql` and `sf_compare.sql`.
