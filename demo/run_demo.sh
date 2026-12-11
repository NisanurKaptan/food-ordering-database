#!/usr/bin/env bash
# Runs the whole demo for the video, in the order the assignment lists it:
# build from empty, tests, two procedures, a concurrency experiment, denied
# permissions. Before each part it prints a title and what to look at, and
# waits for Enter, so a silent screen recording explains itself.
#
# Usage (from anywhere): demo/run_demo.sh          (waits for Enter at each step)
#                        demo/run_demo.sh --auto   (waits a fixed time instead,
#                                                   for an unattended recording)
#
# WARNING: part 1 drops and rebuilds the database cmpe351_food.
set -uo pipefail          # no -e: the demos show errors on purpose
cd "$(dirname "$0")/.."

DB=cmpe351_food
AUTO=0; [[ "${1:-}" == "--auto" ]] && AUTO=1
BLOCK_SECONDS=10          # --auto: reading time after each block of the demos
if (( AUTO )); then PSQL_PAUSE="-v demo_pause=1 -v demo_sleep=$BLOCK_SECONDS"
else PSQL_PAUSE="-v demo_pause=1"; fi
BOLD=$'\e[1m'; DIM=$'\e[2m'; BLUE=$'\e[1;34m'; GREEN=$'\e[32m'; OFF=$'\e[0m'

# title "1/5" "Heading" "caption line" ...
title() {
  clear
  local n="$1" heading="$2"; shift 2
  printf '%s\n' "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${OFF}"
  printf '%s\n' "${BLUE}  ${n}  ${heading}${OFF}"
  printf '%s\n' "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${OFF}"
  for line in "$@"; do printf '  %s\n' "$line"; done
  echo
}

# run "command": show it as typed, then run it
run() {
  printf '%s\n' "${GREEN}\$ $1${OFF}"
  bash -c "$1"
  echo
}

# next [seconds]: wait for Enter, or with --auto sleep (default 6 s)
next() {
  if (( AUTO )); then sleep "${1:-6}"
  else read -r -p "${DIM}                                              [Enter: next step]${OFF} " _
  fi
}

# --------------------------------------------------------------------------
title "" "CMPE 351 Project 03 · S3 Food Ordering (Lezzet Durağı)" \
  "PostgreSQL 17, schema food. Student: Nisanur Kaptan." \
  "" \
  "This video shows:" \
  "  1/5  build.sh on an empty database" \
  "  2/5  the tests (business rules BR1-BR12, roles)" \
  "  3/5  procedure place_order, as the order clerk login   + denied permissions" \
  "  4/5  procedure complete_prep_batch, as the kitchen login + a denied permission" \
  "  5/5  concurrency experiment G2.3: a deadlock and its fix"
next 10

# --------------------------------------------------------------------------
title "1/5" "Build from an empty database" \
  "The database is dropped, so the build starts from nothing." \
  "build.sh runs: reset, schema, functions, triggers, views, roles, seed, indexes." \
  "The seed checks itself: every stock balance must equal the sum of its ledger rows."
run "dropdb --if-exists $DB"
run "./build.sh"
run "psql -X -d $DB -c \"SELECT count(*) AS tables FROM pg_tables WHERE schemaname = 'food'\""
next 8

# --------------------------------------------------------------------------
title "2/5" "Tests" \
  "20_tests.sql tries to break every business rule (BR1-BR11)." \
  "PASS = the database refused. It also shows two procedures leave nothing behind" \
  "when they fail halfway. Everything runs in transactions that roll back."
run "psql -X -v ON_ERROR_STOP=1 -d $DB -f sql/20_tests.sql 2>&1 | grep -E 'PASS|FAIL' | sed 's/^.*NOTICE:  //'"
next 14
title "2/5" "Tests: roles and privileges" \
  "21_security_tests.sql switches to each role with SET ROLE and shows" \
  "one allowed and one denied action per role (BR12 included): 26 checks."
run "psql -X -v ON_ERROR_STOP=1 -d $DB -f sql/21_security_tests.sql 2>&1 | grep -E 'PASS|FAIL' | sed 's/^.*NOTICE:  //'"
next 14

# --------------------------------------------------------------------------
title "3/5" "Procedure place_order, logged in as demo_order_clerk" \
  "1. The clerk builds a cart; triggers fill the unit price and the subtotal." \
  "2. place_order reserves every ingredient: watch 'reserved' go up." \
  "   Total = (600 + 30 fee) x 1.20 VAT = 756.00." \
  "3. A cart for 500 pides: place_order refuses it, nothing changes (all or nothing)." \
  "4. Denied on purpose: reading phone numbers (BR12) and setting a status by hand."
next 12
run "psql -X -d $DB -U demo_order_clerk $PSQL_PAUSE -f demo/demo_1_order_clerk.sql"
next

# --------------------------------------------------------------------------
title "4/5" "Procedure complete_prep_batch, logged in as demo_kitchen_clerk" \
  "1. The kitchen plans one batch of KOFTE-MIX at BJK on its plan-board view." \
  "2. complete_prep_batch uses the 7 components and adds 5 kg of mix," \
  "   in one transaction (BR7): every component goes down, the mix goes up." \
  "3. Denied on purpose: the kitchen cannot write the stock ledger directly."
next 10
run "psql -X -d $DB -U demo_kitchen_clerk $PSQL_PAUSE -f demo/demo_2_kitchen_clerk.sql"
next

# --------------------------------------------------------------------------
title "5/5" "Concurrency G2.3: deadlock between two orders" \
  "Two psql sessions, A and B, one step every 1.5 s; every line is timestamped." \
  "Both orders need BEEF-MINCE and PIDE-DOUGH at the same branch." \
  "" \
  "Part 1 (until ~9 s): A locks BEEF-MINCE first, B locks PIDE-DOUGH first." \
  "  Each then waits for the other. After 1 s PostgreSQL aborts B:" \
  "  'ERROR: deadlock detected' is the EXPECTED result of this part." \
  "Part 2 (from ~12 s): place_order always locks in ingredient_id order." \
  "  B now just waits for A's locks and then places its order: no deadlock." \
  "Both parts roll back; the data is unchanged."
next 15
run "concurrency/run_two_sessions.sh concurrency/g2_3_session_a.sql concurrency/g2_3_session_b.sql"
next 12

# --------------------------------------------------------------------------
title "" "End" \
  "All four concurrency experiments, the EXPLAIN analysis, the privilege matrix" \
  "and the design decisions are in docs/REPORT.pdf." \
  "" \
  "${BOLD}Thank you.${OFF}"
(( AUTO )) && sleep 5
exit 0
