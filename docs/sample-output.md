# Sample verify.sh output

Run against `chetan-onb-heroku-connect` on 2026-12-30.

```
--- Cross-object: contacts whose synced Account name is stale
        sfid        |     synced_acct_name      |        live_acct_name        
--------------------+---------------------------+------------------------------
 0035j00001DS4DqAAL | Pyramid Construction Inc. | Pyramid Construction RENAMED
(1 row)

--- Time-dependent: synced age vs live age (first 5)
        sfid        | synced_age_days | live_age_days | mins_behind 
--------------------+-----------------+---------------+-------------
 0035j00001DS4E0AAL |            1167 |          1167 |         112
 0035j00001DS4E5AAL |            1167 |          1167 |         112
 0035j00001DS4E6AAL |            1167 |          1167 |         112
 0035j00001DS4E2AAL |            1167 |          1167 |         112
 0035j00001DS4DnAAL |            1167 |          1167 |         112
(5 rows)

--- Same-object: synced vs live length mismatches (expect none)
 sfid | synced | live 
------+--------+------
(0 rows)

```
