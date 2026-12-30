#!/usr/bin/env bash
# End-to-end load test: seed -> SQL checks (Options 1, 2) -> service checks (Option 4) -> cleanup.
# Usage: loadtest/run.sh <heroku-app> <sf-cli-org-alias> [contacts=1000] [accounts=100]
# Rows are written like Heroku Connect writes them (xmlbinary='hex'), so nothing is sent to Salesforce.
set -euo pipefail
APP="${1:?usage: $0 <heroku-app> <sf-org-alias> [contacts] [accounts]}"; ORG="${2:?sf org alias}"
N="${3:-1000}"; A="${4:-100}"; R=$((A / 5)); PORT="${PORT:-3111}"
DIR="$(cd "$(dirname "$0")" && pwd)"
export DATABASE_URL="$(heroku config:get DATABASE_URL -a "$APP")"
cleanup() { [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null || true; psql "$DATABASE_URL" -q -f "$DIR/cleanup.sql" >/dev/null; echo "cleaned up"; }
trap cleanup EXIT

echo "== before"; psql "$DATABASE_URL" -At -c "select 'contacts',count(*) from salesforce.contact" -c "select 'trigger_log',count(*) from salesforce._trigger_log"
echo "== seed $N contacts, $A accounts"; psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -v contacts="$N" -v accounts="$A" -f "$DIR/seed.sql"
echo "== write-back guard (both must be 0)"
psql "$DATABASE_URL" -At -c "select 'trigger_log',count(*) from salesforce._trigger_log" -c "select 'pending',count(*) from salesforce.contact where _hc_lastop='PENDING'"
echo "== SQL checks"; psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -v renamed="$R" -f "$DIR/checks.sql"

echo "== service checks"
( cd "$DIR/../service" && SF_ORG="$ORG" PORT="$PORT" node src/server.js >/tmp/loadtest-service.log 2>&1 ) & PID=$!
sleep 3
echo "-- /verify Contact"; curl -s "localhost:$PORT/verify?object=Contact" | jq -c '{records, summary:(.summary|map_values({kind,checked,stale,error}))}'
IDS="$(psql "$DATABASE_URL" -At -c "select json_agg(sfid) from salesforce.contact where sfid like 'LTC%'")"
echo "{\"object\":\"Contact\",\"fields\":[\"*\"],\"ids\":$IDS}" > /tmp/loadtest-req.json
echo "-- /calculate for $N ids"; curl -s -XPOST "localhost:$PORT/calculate" -d @/tmp/loadtest-req.json -o /tmp/loadtest-calc.json
jq -c '{count, errors:[.fields[]|.error]|map(select(.))}' /tmp/loadtest-calc.json
jq -r '.results[]|[.id,.values.Acct_Name_F__c.calculated,.values.Age_Days_F__c.calculated]|@tsv' /tmp/loadtest-calc.json | sort > /tmp/loadtest-svc.tsv
psql "$DATABASE_URL" -At -F$'\t' -c "select sfid, acct_name_f__c, age_days_f__c::int from formula_calc.contact_formula where sfid like 'LTC%'" | sort > /tmp/loadtest-pg.tsv
echo "-- service vs stored tables: differing rows = $(comm -3 /tmp/loadtest-svc.tsv /tmp/loadtest-pg.tsv | wc -l | tr -d ' ') (expect 0)"
