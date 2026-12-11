# Indexes and query optimization (Part F)

Indexes: `sql/07_indexes.sql`. Measurements: `perf/explain_experiments.sql`.
Full, unedited output of the last run: `docs/explain_output.txt`.

## Setup

- PostgreSQL 17.11 on a laptop (Apple silicon), default settings
  (`shared_buffers` 128 MB, `random_page_cost` 4).
- Database built with `./build.sh`, then `perf/generate_perf_data.sql`:
  `stock_movement` grows from 52,734 to 372,734 rows (4,990 pages, 39 MB).
  The extra rows are 2024–2025 history (stock counts and disposals that cancel
  out), so every query still returns the same answer.
- `ANALYZE stock_movement, customer` runs at the start of the measurement
  script; the performance script itself also ends with `ANALYZE`. Before the
  index-only scan of E3, `VACUUM (ANALYZE)` sets the visibility map.
- "Before" drops the index inside a transaction and rolls back, so the index
  comes back without a rebuild. Each query runs once before it is measured, so
  both measurements read from the cache: the difference comes from the plan.
- Times are one run each and move by a few per cent between runs; the plan
  shapes and buffer counts do not.

## Indexes

| Index | Kind | Size | Serves |
| --- | --- | --- | --- |
| `stock_movement_branch_ingredient_time_idx (branch_id, ingredient_id, moved_at)` | foreign key + composite | 16 MB | joins from a stock row to its movements: BR6 check, Q7 |
| `stock_movement_consumption_idx (ingredient_id, moved_at) INCLUDE (quantity) WHERE kind IN ('ORDER_USAGE','PREP_OUT')` | partial, covering | 1.9 MB | Q18, Q7 |
| `customer_email_lower_key (lower(email))` | expression, unique (in `01_schema.sql`) | — | look-up by e-mail in any case |

**Column order of the composite index.** `branch_id` and `ingredient_id` are
compared with `=`; they come first, so the index jumps straight to one stock
row's movements. `moved_at` is compared with a range or used for `max`; it
comes last, where the entries of one stock row are already in time order. With
`moved_at` first, the index could serve a time range over all stock rows, but
could not find one stock row without scanning a whole time range.

**Why the partial index is small.** It stores only usage rows: 47,729 of
372,734 (13 %). It is 1.9 MB against 16 MB for the composite index, and an
insert of any other kind of movement does not touch it at all.

## E1 — BR6 check: is every stock row equal to the sum of its movements?

The consistency check used in the seed and in `sql/20_tests.sql`. Not one of
the 20 queries, but the slowest query of the project on the full ledger.

```sql
SELECT count(*) FROM branch_stock s
 WHERE s.on_hand <> (SELECT coalesce(sum(m.quantity), 0) FROM stock_movement m
                      WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id);
```

| | Plan for the subquery (252 runs) | Time |
| --- | --- | --- |
| Before | `Seq Scan on stock_movement` — 372,734 rows read per stock row, 1,479 kept | **2,365 ms** |
| After | `Bitmap Index Scan on stock_movement_branch_ingredient_time_idx` → `Bitmap Heap Scan` | **65 ms** |

The correlated subquery runs once per stock row. Without an index on the
foreign key, each run reads the whole ledger: 252 × 372,734 ≈ 94 million rows.
With the index, each run reads only that stock row's ~1,480 entries. The
planner takes a *bitmap* scan, not a plain index scan: 1,480 rows are spread
over many pages, and the bitmap collects the page numbers first and then reads
each page once, in physical order. **36× faster.**

## E2 — Q7: dead stock

| | Plan | Time |
| --- | --- | --- |
| Before | the usage rows for the last 90 days: `Seq Scan on stock_movement` (47,729 of 372,734 kept); last use per output row: `Seq Scan` × 4 | **74.6 ms** |
| After | usage rows: `Bitmap Index Scan on stock_movement_consumption_idx`; last use: `Index Scan Backward using stock_movement_consumption_idx` (1 row each) | **35.8 ms** |

Two changes. The anti-join needs every usage movement of the last 90 days:
the partial index holds exactly the usage rows, so the bitmap scan reads those
and skips the 325,000 others. "Last used at" is `max(moved_at)` for one
ingredient: the index is sorted by `(ingredient_id, moved_at)`, so a
*backward* scan finds the newest entry first and stops after one row.

What remains: `max(moved_at)` over the whole ledger (the end of the data) is
still a `Parallel Seq Scan`, because neither index starts with `moved_at`. An
index on `moved_at` would turn it into one backward index step, but it would
be a third index on the busiest table for one CTE; we did not add it.

## E3 — Q18: ABC classification

| | Plan | Time |
| --- | --- | --- |
| Before (no index) | `Parallel Seq Scan on stock_movement`, filter on kind and 2026 | **12.5 ms** |
| After | `Index Only Scan using stock_movement_consumption_idx`, 56 loops, `Heap Fetches: 0` | **4.8 ms** |
| M2 form, index present | `Seq Scan on stock_movement`, all 372,734 rows into the join | **48.1 ms** |

**Index-only scan.** The index has `ingredient_id` and `moved_at` as keys and
`quantity` as an INCLUDE column, so it holds everything Q18 reads from the
ledger. `Heap Fetches: 0` means not a single table page was read: the
visibility map (set by `VACUUM`) told PostgreSQL that every row on those pages
is visible to all transactions, so the index entry alone is enough.

**Why Q18 was rewritten.** In M2, the conditions on kind and date were inside
an aggregate: `sum(m.quantity) FILTER (WHERE m.kind IN (...) AND m.moved_at ...)`.
A `FILTER` decides which rows the *aggregate* counts, after the join has
produced them; it does not restrict which rows are *read*. So the join read all
372,734 movements, and the partial index could not be used, because the query
never said that it needs only usage rows. With the same conditions in the
`LEFT JOIN … ON` clause, they restrict the scan of `stock_movement`, and the
planner can prove they imply the index's `WHERE kind IN (...)`. The answer is
the same (identical output, checked with a checksum): an ingredient without
usage still gets its row from the `LEFT JOIN`, with quantity 0. The rewrite
alone, without the index, is already 4× faster (48 → 12.5 ms).

## E4 — An available index that PostgreSQL does not use

**Low selectivity.**

```sql
SELECT sum(quantity) FROM stock_movement WHERE branch_id = 1;
```

The composite index starts with `branch_id`, but the plan is a
`Parallel Seq Scan` (6.7 ms). The statistics explain why:

| attname | n_distinct | most_common_vals | most_common_freqs |
| --- | --- | --- | --- |
| branch_id | 4 | {1,2,3,4} | {0.256, 0.253, 0.249, 0.242} |

Branch 1 is a quarter of the table, about 95,000 rows spread over all 4,990
pages. An index scan would visit nearly every page anyway, in random order and
with the index pages on top; reading the table front to back is cheaper. The
same index *is* used when the condition is selective:
`WHERE branch_id = 1 AND ingredient_id = 4` matches 1,470 rows, and the plan is
a bitmap index scan (0.36 ms).

**Small table.** `WHERE lower(email) = lower('…')` on `customer` uses a
`Seq Scan`, although `customer_email_lower_key` matches the expression exactly.
The table has 138 rows on 4 pages. The planner's estimate: sequential scan 6.07,
index scan 8.16 (forced with `enable_seqscan = off` for comparison). Reading 4
pages in order is cheaper, in the cost model, than an index page plus a table
page in random order. The real times (0.024 ms vs 0.005 ms) are in
microseconds: on a table this small, the choice does not matter. Once the
customer table grows to a few hundred pages, the same estimate turns in favour
of the index.

## Summary

| Experiment | Before | After | Change in the plan |
| --- | --- | --- | --- |
| E1 BR6 check | 2,365 ms | 65 ms | seq scan per stock row → bitmap index scan on the foreign key |
| E2 Q7 | 74.6 ms | 35.8 ms | seq scans → bitmap scan and backward index scan on the partial index |
| E3 Q18 | 12.5 ms (48.1 ms in the M2 form) | 4.8 ms | parallel seq scan → index-only scan, no heap fetches |
| E4 | — | — | seq scan kept: 25 % selectivity; 4-page table |
