#!/usr/bin/env bash
# Recalculates time-dependent formulas (TODAY()/NOW()). Run on a schedule,
# e.g. Heroku Scheduler every 10 minutes:  psql "$DATABASE_URL" -c "select formula_calc.refresh_time_formulas()"
set -euo pipefail
APP="${1:?usage: $0 <heroku-app>}"
psql "$(heroku config:get DATABASE_URL -a "$APP")" -c "select formula_calc.refresh_time_formulas() as rows_updated"
