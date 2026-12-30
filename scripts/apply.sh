#!/usr/bin/env bash
# Usage: scripts/apply.sh <heroku-app>
set -euo pipefail
APP=""
DB="$(heroku config:get DATABASE_URL -a "$APP")"
psql "$DB" -v ON_ERROR_STOP=1 -f "$(dirname "$0")/../sql/01_formula_views.sql"
