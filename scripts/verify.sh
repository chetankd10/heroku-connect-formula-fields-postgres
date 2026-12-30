#!/usr/bin/env bash
# Shows stale Heroku Connect formula values vs live Postgres values.
set -euo pipefail
APP="${1:-chetan-onb-heroku-connect}"
DB="$(heroku config:get DATABASE_URL -a "$APP")"
psql "$DB" <<'SQL'
\echo '--- Cross-object: contacts whose synced Account name is stale'
select sfid, synced_acct_name, live_acct_name from formula_calc.contact_drift where cross_object_stale;
\echo '--- Time-dependent: synced age vs live age (first 5)'
select sfid, synced_age_days, live_age_days, mins_behind from formula_calc.contact_drift limit 5;
\echo '--- Same-object: synced vs live length mismatches (expect none)'
select a.sfid, a.name_len_f__c as synced, c.name_len_f__c as live
from salesforce.account a join formula_calc.account_calc c using (sfid)
where a.name_len_f__c is distinct from c.name_len_f__c;
SQL
