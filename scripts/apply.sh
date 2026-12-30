#!/usr/bin/env bash
# Usage: scripts/apply.sh <heroku-app>   (default: chetan-onb-heroku-connect)
set -euo pipefail
APP="${1:-chetan-onb-heroku-connect}"
DB="$(heroku config:get DATABASE_URL -a "$APP")"
psql "$DB" -v ON_ERROR_STOP=1 -f "$(dirname "$0")/../sql/01_formula_views.sql"
