# Load test: 1000 contacts, 100 accounts

`seed.sql` inserts 100 accounts (`LTA...`) and 1000 contacts (`LTC...`) the way Heroku Connect itself writes
(`set xmlbinary = 'hex'`), so the rows are marked SYNCED and are **not** queued for write-back to Salesforce
(`_trigger_log` stayed at 0). `cleanup.sql` removes exactly those rows.

Seeded "synced" values: every 10th contact has a stale account name, and the minutes values are 3 hours old.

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
