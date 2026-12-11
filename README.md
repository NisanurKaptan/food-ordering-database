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

## Milestone 2 deliverables (tag `m2`)

| Deliverable | File |
| --- | --- |
| Schema: 28 tables, keys, `UNIQUE` for every other candidate key, `CHECK`, domains and enums | `sql/01_schema.sql` |
| Sample data for 1 January – 31 December 2026, consistency checks at the end | `sql/06_seed.sql`, generator `seed/generate_seed.py` |
| Build from an empty database (about 15 s) | `build.sh` |
| Queries 1–20, each with its question and expected row count | `sql/10_queries.sql` |
| The five required views and the updatable view `v_planned_prep_batches` (`WITH CHECK OPTION`) | `sql/04_views.sql` |
| Demonstration of a rejected update through the updatable view | `sql/20_tests.sql` (section Views) |

Done early because the M2 work needs them: trigger 1 (stock ledger → current
stock, `sql/03_triggers.sql`), needed by the seed; function
`portions_available` (`sql/02_functions.sql`), needed by `v_menu_availability`.

### Data volumes

| Data | Minimum | In the seed |
| --- | --- | --- |
| Branches / employees (couriers) | 4 / 40 (≥ 12) | 4 / 42 (16) |
| Customers / addresses (cities) / suppliers | 120 / 180 (≥ 8) / 12 | 138 / 197 (9) / 12 |
| Categories / menu items / ingredients (prepared) | 6 / 30 / 60 (≥ 5) | 6 / 32 / 63 (7) |
| Recipe lines / prep recipe lines | every menu item / every prepared ingredient | 147 / 37 (none missing) |
| Supplier–ingredient offers | 120 | 122 |
| Orders / order lines | 400 / 1,200 | 5,474 / 11,994 |
| Purchase orders / prep batches | 100 / 60 | 1,788 / 276 |
| Campaigns / courier shifts | 6 / 300 | 6 / 5,840 |
| Payments / wallet transactions / reviews | every delivered order fully paid / 200 / 150 | 5,570, no delivered order unpaid / 2,323 / 1,433 |
| Stock movements (ledger) | consistent with the documents | 52,734 |

### Queries

```bash
psql -X -d cmpe351_food -f sql/10_queries.sql
```

| # | Question | Rows |
| --- | --- | --- |
| 1 | Food cost per portion and % of menu price | 32 |
| 2 | Ingredients below reorder level, with preferred supplier | 32 |
| 3 | Customers who never placed an order (LEFT JOIN / NOT EXISTS) | 27 + 27 |
| 4 | Net sales per month | 12 |
| 5 | Top 3 menu items per branch | 13 (one tie) |
| 6 | Couriers rated above the overall average | 7 |
| 7 | Dead stock: no usage in the last 90 days of the data | 4 |
| 8 | Orders whose stored total differs from the lines (must be empty) | 0 |
| 9 | Shortages for all planned prep batches | 1 |
| 10 | Cheapest vs. preferred supplier per ingredient | 58 |
| 11 | Employees with manager and branch headcount | 42 |
| 12 | Campaigns above 80 % of their maximum uses | 2 |
| 13 | Minutes from placing to delivery per branch and quarter | 16 |
| 14 | Suppliers that sell every ingredient of YAY (relational division) | 1 |
| 15 | Cities with addresses but no branch, and with both | 9 |
| 16 | Stock value per branch with a grand total (ROLLUP) | 5 |
| 17 | Share of orders delivered within 30 minutes, per month | 12 |
| 18 | ABC classification of ingredients by consumption value | 56 |
| 19 | Wallet history of customer 83 with running balance | 20 |
| 20 | Late deliveries with each courier's late count | 450 |

## Requirements

- PostgreSQL 16 or 17 (`psql` on the `PATH`)
- A database role to build with (see below)

## Database role

Run the build, the tests and the query scripts as **one** role, the *build
role*: it creates schema `food` and owns every object in it. The simplest
choice is the local superuser (the default role of a Homebrew or Postgres.app
installation, or `postgres` on Linux). To use another role, set `PGUSER`:

```bash
PGUSER=food_builder ./build.sh
```

A role that is not a superuser works if it has these privileges (checked on
PostgreSQL 17 with a `NOSUPERUSER` role; the build ran without errors or
warnings):

| Step | Privilege the build role needs |
| --- | --- |
| `build.sh` when the database does not exist yet | `CREATEDB` (it runs `createdb`) |
| `build.sh` when the database exists | owner of the database (to create schema `food`) |
| `sql/00_reset.sql`, `sql/05_security.sql` | `CREATEROLE`: the project roles are cluster-wide and the build drops and creates them (Final) |
| `sql/20_tests.sql`, `sql/10_queries.sql` | nothing more: the build role owns the tables, and the tests roll back |
| `sql/21_security_tests.sql` | permission to `SET ROLE` to every project role: a superuser, or membership `WITH SET TRUE` (Final) |

```sql
-- once, as a superuser
CREATE ROLE food_builder LOGIN CREATEDB CREATEROLE;
```

## Build

`build.sh` creates everything in an empty database. It stops at the first error.

```bash
./build.sh                 # uses database cmpe351_food
./build.sh my_database     # or any other database name
```

## Sample data

`sql/06_seed.sql` is generated by `seed/generate_seed.py` (Python 3, standard
library only, fixed random seed, so the output is always the same). The build
does not need Python; regenerate only after changing the generator:

```bash
python3 seed/generate_seed.py
```

The generator simulates 2026 event by event (orders, prep batches, supplier
deliveries, waste, stock counts), so stock never goes negative, couriers never
carry more than 3 orders and wallets never go below zero. The end of the seed
checks every ledger against its balance and stops the build if one differs.

## Tests

Run as the build role (see Database role).

```bash
psql -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/20_tests.sql
psql -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/21_security_tests.sql
```

## Performance data

Kept out of the main build so the build stays fast.

```bash
psql -v ON_ERROR_STOP=1 -d cmpe351_food -f perf/generate_perf_data.sql
```

It adds 320,000 stock movements (about 20 s). Then the index experiments
(each "before" plan drops an index inside a transaction that is rolled back):

```bash
psql -X -d cmpe351_food -f perf/explain_experiments.sql
```

Results and plans: `docs/performance.md`, raw output `docs/explain_output.txt`.

## Concurrency experiments

Each experiment uses two `psql` sessions. Run `concurrency/g2_N_session_a.sql` and
`concurrency/g2_N_session_b.sql` step by step in two terminals (steps `A1`, `B2`,
`A3`, ... in number order), or let the runner do it and print a timeline:

```bash
concurrency/run_two_sessions.sh concurrency/g2_1_session_a.sql concurrency/g2_1_session_b.sql
```

Timelines with the real output: `docs/concurrency.md`.

| Experiment | Case | Expected outcome |
| --- | --- | --- |
| G2.1a | Two wallet payments (300 + 400 TRY from 500 TRY), read–check–write in READ COMMITTED | Lost update: both succeed, final balance 100.00 |
| G2.1b | Same with `SELECT … FOR UPDATE` | Second payment waits, reads 200.00, is rejected; balance 200.00 |
| G2.1c | Same with one `UPDATE … WHERE wallet_balance >= amount` | Second update changes 0 rows and is rejected; balance 200.00 |
| G2.2 | G2.1a under REPEATABLE READ | Second payment: `could not serialize access due to concurrent update`; the retry reads 200.00 and is rejected |
| G2.3a | Two orders reserve BEEF-MINCE and PIDE-DOUGH in opposite order | `deadlock detected`; one transaction is aborted |
| G2.3b | Both orders through `place_order` (locks in `ingredient_id` order) | Second order waits, then is placed; no deadlock |
| G2.4a/c | Two dispatchers give a courier carrying 2 one more order each, READ COMMITTED / REPEATABLE READ | Write skew: both succeed, the courier carries 4 |
| G2.4b | Same, SERIALIZABLE | Second `COMMIT` fails: `could not serialize access due to read/write dependencies` |
| G2.4d | Both through `dispatch_order` (courier row locked) | Second dispatch waits, counts 3 and is rejected |

G2.1 to G2.3 create their own test rows and remove them at the end. G2.4
commits dispatches and stock movements, and the stock ledger cannot be
edited back, so it runs in a throw-away copy of the database:

```bash
createdb -T cmpe351_food cmpe351_food_g2
concurrency/run_two_sessions.sh concurrency/g2_4_session_a.sql concurrency/g2_4_session_b.sql cmpe351_food_g2
dropdb cmpe351_food_g2
```

The complete output of each run is in `docs/concurrency_runs/`.

## Documents

- `docs/requirements.md` — actors, tasks, assumptions
- `docs/normalization.md` — Part B2 and B3
- `normalization/b2_lossless_check.sql` — lossless-join check for B2 on sample data
  (temporary tables, rolled back):
  `psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f normalization/b2_lossless_check.sql`
- `normalization/b3_zone_courier_check.sql` — B3: the FD lost by the BCNF
  decomposition, and the constraints that enforce both FDs (rolled back):
  `psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f normalization/b3_zone_courier_check.sql`

  Both check scripts stop with exit status 3 when a result differs from the
  expected one, and with 0 when every check passes.
- `docs/ER.pdf` — ER diagram (Chen notation); source `docs/er/er_v1.puml`,
  text version and modelling decisions in `docs/er-model.md`. Rebuild with:
  `PLANTUML_LIMIT_SIZE=8192 plantuml -tsvg docs/er/er_v1.puml && rsvg-convert -f pdf -o docs/ER.pdf docs/er/er_v1.svg`
- `docs/security.md` — roles, privilege matrix, security decisions
- `docs/performance.md` — indexes and EXPLAIN ANALYZE before/after
- `docs/concurrency.md` — concurrency experiments G2.1–G2.4: results table and timelines
- `docs/REPORT.pdf` — final report. Source: `docs/report/report.html` and
  `report.css`; rebuild with `docs/report/build_report.sh` (headless Google
  Chrome prints the HTML to A4 and the script checks the 10–15 page limit)

## Demo video

https://drive.google.com/file/d/17lFuDqO3Ilfmu-Z8OWg6DrMsyEEdNCCH/view?usp=sharing

A silent run of `demo/run_demo.sh --auto` (3 min 20 s) with titles on screen: the build on an empty
database, the tests, the procedures `place_order` and `complete_prep_batch` with denied permissions,
and concurrency experiment G2.3. See `demo/VIDEO_SCRIPT.md`.
