#!/usr/bin/env bash
# Rebuilds the whole project database from empty.
# Usage: ./build.sh [database_name]
set -euo pipefail

DB="${1:-cmpe351_food}"
cd "$(dirname "$0")"

# Create the database if it does not exist yet.
if ! psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$DB'" | grep -q 1; then
  createdb "$DB"
fi

FILES=(
  sql/00_reset.sql
  sql/01_schema.sql
  sql/02_functions.sql
  sql/03_triggers.sql
  sql/04_views.sql
  sql/05_security.sql
  sql/06_seed.sql
  sql/07_indexes.sql
)

start=$(date +%s)
for f in "${FILES[@]}"; do
  echo ">> $f"
  psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"
done
echo "Build finished in $(( $(date +%s) - start )) s (database: $DB)"
