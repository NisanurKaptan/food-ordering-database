Scenario: S3 — Food Ordering

# CMPE 351 · Project 03 — Lezzet Durağı (schema `food`)

PostgreSQL database for a restaurant chain: menu, recipes, ingredient stock,
orders, couriers and wallets.

## Milestone 1 deliverables (tag `m1`)

| Deliverable | File |
| --- | --- |
| Requirements document (actors, tasks, assumptions) | `docs/requirements.md` |
| ER diagram v1 | `docs/ER.pdf` (model notes: `docs/er-model.md`) |
| Part B2 — normalizing the legacy export | `docs/normalization.md` §B2, check script `normalization/b2_lossless_check.sql` |
| Part B3 — 3NF-but-not-BCNF case | `docs/normalization.md` §B3, check script `normalization/b3_zone_courier_check.sql` |

## Requirements

- PostgreSQL 16 or 17 (`psql` on the `PATH`)
- A role that can create databases and roles (the default local superuser is fine)

## Build

`build.sh` creates everything in an empty database. It stops at the first error.

```bash
./build.sh                 # uses database cmpe351_food
./build.sh my_database     # or any other database name
```

## Tests

```bash
psql -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/20_tests.sql
psql -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/21_security_tests.sql
```

## Performance data

Kept out of the main build so the build stays fast.

```bash
psql -v ON_ERROR_STOP=1 -d cmpe351_food -f perf/generate_perf_data.sql
```

## Concurrency experiments

Each experiment uses two `psql` sessions. Run `concurrency/g2_N_session_a.sql` and
`concurrency/g2_N_session_b.sql` step by step in two terminals, as described in
the report.

## Documents

- `docs/requirements.md` — actors, tasks, assumptions
- `docs/normalization.md` — Part B2 and B3
- `normalization/b2_lossless_check.sql` — lossless-join check for B2 on sample data
  (temporary tables, rolled back):
  `psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f normalization/b2_lossless_check.sql`
- `normalization/b3_zone_courier_check.sql` — B3: the FD lost by the BCNF
  decomposition, and the constraints that enforce both FDs (rolled back):
  `psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f normalization/b3_zone_courier_check.sql`
- `docs/ER.pdf` — ER diagram (Chen notation); source `docs/er/er_v1.puml`,
  text version and modelling decisions in `docs/er-model.md`. Rebuild with:
  `PLANTUML_LIMIT_SIZE=8192 plantuml -tsvg docs/er/er_v1.puml && rsvg-convert -f pdf -o docs/ER.pdf docs/er/er_v1.svg`
- `docs/REPORT.pdf` — final report

## Demo video

TODO (final submission)
