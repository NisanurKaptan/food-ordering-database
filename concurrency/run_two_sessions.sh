#!/usr/bin/env bash
# Runs a two-session concurrency experiment automatically, so that its
# timeline can be reproduced with one command.
#
# Usage: concurrency/run_two_sessions.sh SESSION_A.sql SESSION_B.sql [DATABASE] [PAUSE_SECONDS]
#   e.g. concurrency/run_two_sessions.sh concurrency/g2_1_session_a.sql concurrency/g2_1_session_b.sql
#
# How it works: each session file is cut into steps at the lines
# "-- Step A1", "-- Step B2", ... Two psql processes are started, each reading
# its input from a named pipe (FIFO). The steps are sent in the order of their
# numbers, with a pause between them. A step that has to wait for a lock simply
# blocks its psql process; the next step still goes to the other session.
# Every output line gets the time since the start and the session name, so a
# statement that waited shows up when the lock was released.
# Needs bash and perl (both are present on macOS and Linux).
set -euo pipefail

A="$1"
B="$2"
DB="${3:-cmpe351_food}"
PAUSE="${4:-1.5}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkfifo "$WORK/a" "$WORK/b"

T0=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
export T0
elapsed() { perl -MTime::HiRes=time -e 'printf "%5.1fs", time - $ENV{T0}'; }
label() { perl -MTime::HiRes=time -e '$| = 1; my $w = shift;
                                      while (<STDIN>) { s{psql:\S*/([ab]):}{psql:$1:};   # drop the temp FIFO path
                                                        printf "%5.1fs  %-9s %s", time - $ENV{T0}, $w, $_ }' "$1"; }

psql -X -d "$DB" -f "$WORK/a" 2>&1 | label "A" &
PA=$!
psql -X -d "$DB" -f "$WORK/b" 2>&1 | label "      B" &
PB=$!
exec 3>"$WORK/a" 4>"$WORK/b"   # keep both pipes open until the end

# Print "<step number> TAB <session> TAB <line>" for every line inside a step.
steps() {
  awk -v who="$2" '
    /^-- Step [AB][0-9]+/ { match($0, /[0-9]+/); n = substr($0, RSTART, RLENGTH); next }
    n != ""               { gsub(/\t/, "    "); print n "\t" who "\t" $0 }' "$1"
}

last=""
while IFS=$'\t' read -r n who line; do
  if [[ "$n" != "$last" ]]; then
    [[ -n "$last" ]] && sleep "$PAUSE"
    echo "$(elapsed)  --------- step $who$n"
    last="$n"
  fi
  if [[ "$who" == A ]]; then printf '%s\n' "$line" >&3; else printf '%s\n' "$line" >&4; fi
done < <({ steps "$A" A; steps "$B" B; } | sort -t$'\t' -k1,1n -s)

sleep "$PAUSE"
exec 3>&- 4>&-
wait "$PA" "$PB"
