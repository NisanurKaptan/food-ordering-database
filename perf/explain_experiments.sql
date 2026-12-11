-- Part F: EXPLAIN (ANALYZE, BUFFERS) before and after each index.
-- Needs the performance data. Run as the build role:
--   ./build.sh && psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f perf/generate_perf_data.sql
--   psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f perf/explain_experiments.sql
--
-- "Before" is measured by dropping the index inside a transaction and rolling
-- back afterwards: DDL is transactional in PostgreSQL, so the index is back
-- untouched, with no rebuild. (DROP INDEX locks the table for the duration;
-- fine on a test database, not on a busy one.)
-- Every query runs once before it is measured, so that both measurements find
-- the table in the cache and the difference comes from the plan.
-- Results and their explanation: docs/performance.md.

SET search_path = food;
SET client_min_messages = warning;

\echo '== Statistics are fresh: ANALYZE stock_movement, customer'
ANALYZE stock_movement, customer;
SELECT relname, reltuples::bigint AS rows, relpages AS pages
  FROM pg_class WHERE relname IN ('stock_movement', 'customer') ORDER BY relname;

-- ===========================================================================
\echo '== E1. BR6 check: stock rows whose on_hand differs from their movements'
\echo '-- before: no index on the foreign key (branch_id, ingredient_id)'
BEGIN;
DROP INDEX stock_movement_branch_ingredient_time_idx;
SELECT count(*) FROM branch_stock s
 WHERE s.on_hand <> (SELECT coalesce(sum(m.quantity), 0) FROM stock_movement m
                      WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id);
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM branch_stock s
 WHERE s.on_hand <> (SELECT coalesce(sum(m.quantity), 0) FROM stock_movement m
                      WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id);
ROLLBACK;
\echo '-- after: stock_movement_branch_ingredient_time_idx'
SELECT count(*) FROM branch_stock s
 WHERE s.on_hand <> (SELECT coalesce(sum(m.quantity), 0) FROM stock_movement m
                      WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id);
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM branch_stock s
 WHERE s.on_hand <> (SELECT coalesce(sum(m.quantity), 0) FROM stock_movement m
                      WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id);

-- ===========================================================================
\echo '== E2. Q7 dead stock (copy of Q7 in sql/10_queries.sql)'
\echo '-- before: neither ledger index'
BEGIN;
DROP INDEX stock_movement_branch_ingredient_time_idx;
DROP INDEX stock_movement_consumption_idx;
WITH data_end AS (
  SELECT max(moved_at) AS t FROM stock_movement
)
SELECT b.code AS branch_code,
       i.code AS ingredient_code,
       i.name AS ingredient_name,
       s.on_hand,
       i.unit,
       (SELECT max(m.moved_at)
          FROM stock_movement m
         WHERE m.branch_id = s.branch_id
           AND m.ingredient_id = s.ingredient_id
           AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')) AS last_used_at
  FROM branch_stock s
  JOIN branch b     ON b.branch_id     = s.branch_id
  JOIN ingredient i ON i.ingredient_id = s.ingredient_id
 CROSS JOIN data_end d
 WHERE s.on_hand > 0
   AND NOT EXISTS (SELECT 1
                     FROM stock_movement m
                    WHERE m.branch_id     = s.branch_id
                      AND m.ingredient_id = s.ingredient_id
                      AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
                      AND m.moved_at > d.t - interval '90 days')
 ORDER BY b.code, i.code;
EXPLAIN (ANALYZE, BUFFERS)
WITH data_end AS (
  SELECT max(moved_at) AS t FROM stock_movement
)
SELECT b.code AS branch_code,
       i.code AS ingredient_code,
       i.name AS ingredient_name,
       s.on_hand,
       i.unit,
       (SELECT max(m.moved_at)
          FROM stock_movement m
         WHERE m.branch_id = s.branch_id
           AND m.ingredient_id = s.ingredient_id
           AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')) AS last_used_at
  FROM branch_stock s
  JOIN branch b     ON b.branch_id     = s.branch_id
  JOIN ingredient i ON i.ingredient_id = s.ingredient_id
 CROSS JOIN data_end d
 WHERE s.on_hand > 0
   AND NOT EXISTS (SELECT 1
                     FROM stock_movement m
                    WHERE m.branch_id     = s.branch_id
                      AND m.ingredient_id = s.ingredient_id
                      AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
                      AND m.moved_at > d.t - interval '90 days')
 ORDER BY b.code, i.code;
ROLLBACK;
\echo '-- after: both ledger indexes'
WITH data_end AS (
  SELECT max(moved_at) AS t FROM stock_movement
)
SELECT b.code AS branch_code,
       i.code AS ingredient_code,
       i.name AS ingredient_name,
       s.on_hand,
       i.unit,
       (SELECT max(m.moved_at)
          FROM stock_movement m
         WHERE m.branch_id = s.branch_id
           AND m.ingredient_id = s.ingredient_id
           AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')) AS last_used_at
  FROM branch_stock s
  JOIN branch b     ON b.branch_id     = s.branch_id
  JOIN ingredient i ON i.ingredient_id = s.ingredient_id
 CROSS JOIN data_end d
 WHERE s.on_hand > 0
   AND NOT EXISTS (SELECT 1
                     FROM stock_movement m
                    WHERE m.branch_id     = s.branch_id
                      AND m.ingredient_id = s.ingredient_id
                      AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
                      AND m.moved_at > d.t - interval '90 days')
 ORDER BY b.code, i.code;
EXPLAIN (ANALYZE, BUFFERS)
WITH data_end AS (
  SELECT max(moved_at) AS t FROM stock_movement
)
SELECT b.code AS branch_code,
       i.code AS ingredient_code,
       i.name AS ingredient_name,
       s.on_hand,
       i.unit,
       (SELECT max(m.moved_at)
          FROM stock_movement m
         WHERE m.branch_id = s.branch_id
           AND m.ingredient_id = s.ingredient_id
           AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')) AS last_used_at
  FROM branch_stock s
  JOIN branch b     ON b.branch_id     = s.branch_id
  JOIN ingredient i ON i.ingredient_id = s.ingredient_id
 CROSS JOIN data_end d
 WHERE s.on_hand > 0
   AND NOT EXISTS (SELECT 1
                     FROM stock_movement m
                    WHERE m.branch_id     = s.branch_id
                      AND m.ingredient_id = s.ingredient_id
                      AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
                      AND m.moved_at > d.t - interval '90 days')
 ORDER BY b.code, i.code;

-- ===========================================================================
\echo '== E3. Q18 ABC classification (copy of Q18 in sql/10_queries.sql)'
\echo '-- before: no partial index'
BEGIN;
DROP INDEX stock_movement_consumption_idx;
WITH consumption AS (
  SELECT i.ingredient_id,
         i.code,
         i.name,
         coalesce(-sum(m.quantity), 0) AS qty
    FROM ingredient i
    LEFT JOIN stock_movement m
           ON m.ingredient_id = i.ingredient_id
          AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
          AND m.moved_at >= timestamptz '2026-01-01 00:00 Europe/Istanbul'
          AND m.moved_at <  timestamptz '2027-01-01 00:00 Europe/Istanbul'
   WHERE i.batch_yield IS NULL
   GROUP BY i.ingredient_id, i.code, i.name
),
valued AS (
  SELECT c.*, c.qty * o.price AS value
    FROM consumption c
    JOIN supplier_offer o ON o.ingredient_id = c.ingredient_id AND o.is_preferred
),
ranked AS (
  SELECT v.*,
         sum(v.value) OVER (ORDER BY v.value DESC, v.code ROWS UNBOUNDED PRECEDING) - v.value AS value_before,
         sum(v.value) OVER ()                                                                 AS total_value
    FROM valued v
)
SELECT code,
       name,
       round(qty, 3)                                  AS consumed_qty,
       round(value, 2)                                AS consumption_value,
       round(100 * (value_before + value) / total_value, 1) AS cumulative_pct,
       CASE WHEN value_before < 0.80 * total_value THEN 'A'
            WHEN value_before < 0.95 * total_value THEN 'B'
            ELSE 'C'
       END                                            AS abc_class
  FROM ranked
 ORDER BY value DESC, code;
EXPLAIN (ANALYZE, BUFFERS)
WITH consumption AS (
  SELECT i.ingredient_id,
         i.code,
         i.name,
         coalesce(-sum(m.quantity), 0) AS qty
    FROM ingredient i
    LEFT JOIN stock_movement m
           ON m.ingredient_id = i.ingredient_id
          AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
          AND m.moved_at >= timestamptz '2026-01-01 00:00 Europe/Istanbul'
          AND m.moved_at <  timestamptz '2027-01-01 00:00 Europe/Istanbul'
   WHERE i.batch_yield IS NULL
   GROUP BY i.ingredient_id, i.code, i.name
),
valued AS (
  SELECT c.*, c.qty * o.price AS value
    FROM consumption c
    JOIN supplier_offer o ON o.ingredient_id = c.ingredient_id AND o.is_preferred
),
ranked AS (
  SELECT v.*,
         sum(v.value) OVER (ORDER BY v.value DESC, v.code ROWS UNBOUNDED PRECEDING) - v.value AS value_before,
         sum(v.value) OVER ()                                                                 AS total_value
    FROM valued v
)
SELECT code,
       name,
       round(qty, 3)                                  AS consumed_qty,
       round(value, 2)                                AS consumption_value,
       round(100 * (value_before + value) / total_value, 1) AS cumulative_pct,
       CASE WHEN value_before < 0.80 * total_value THEN 'A'
            WHEN value_before < 0.95 * total_value THEN 'B'
            ELSE 'C'
       END                                            AS abc_class
  FROM ranked
 ORDER BY value DESC, code;
ROLLBACK;
\echo '-- after: stock_movement_consumption_idx'
VACUUM (ANALYZE) stock_movement;   -- sets the visibility map, so an index-only scan can skip the table
WITH consumption AS (
  SELECT i.ingredient_id,
         i.code,
         i.name,
         coalesce(-sum(m.quantity), 0) AS qty
    FROM ingredient i
    LEFT JOIN stock_movement m
           ON m.ingredient_id = i.ingredient_id
          AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
          AND m.moved_at >= timestamptz '2026-01-01 00:00 Europe/Istanbul'
          AND m.moved_at <  timestamptz '2027-01-01 00:00 Europe/Istanbul'
   WHERE i.batch_yield IS NULL
   GROUP BY i.ingredient_id, i.code, i.name
),
valued AS (
  SELECT c.*, c.qty * o.price AS value
    FROM consumption c
    JOIN supplier_offer o ON o.ingredient_id = c.ingredient_id AND o.is_preferred
),
ranked AS (
  SELECT v.*,
         sum(v.value) OVER (ORDER BY v.value DESC, v.code ROWS UNBOUNDED PRECEDING) - v.value AS value_before,
         sum(v.value) OVER ()                                                                 AS total_value
    FROM valued v
)
SELECT code,
       name,
       round(qty, 3)                                  AS consumed_qty,
       round(value, 2)                                AS consumption_value,
       round(100 * (value_before + value) / total_value, 1) AS cumulative_pct,
       CASE WHEN value_before < 0.80 * total_value THEN 'A'
            WHEN value_before < 0.95 * total_value THEN 'B'
            ELSE 'C'
       END                                            AS abc_class
  FROM ranked
 ORDER BY value DESC, code;
EXPLAIN (ANALYZE, BUFFERS)
WITH consumption AS (
  SELECT i.ingredient_id,
         i.code,
         i.name,
         coalesce(-sum(m.quantity), 0) AS qty
    FROM ingredient i
    LEFT JOIN stock_movement m
           ON m.ingredient_id = i.ingredient_id
          AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
          AND m.moved_at >= timestamptz '2026-01-01 00:00 Europe/Istanbul'
          AND m.moved_at <  timestamptz '2027-01-01 00:00 Europe/Istanbul'
   WHERE i.batch_yield IS NULL
   GROUP BY i.ingredient_id, i.code, i.name
),
valued AS (
  SELECT c.*, c.qty * o.price AS value
    FROM consumption c
    JOIN supplier_offer o ON o.ingredient_id = c.ingredient_id AND o.is_preferred
),
ranked AS (
  SELECT v.*,
         sum(v.value) OVER (ORDER BY v.value DESC, v.code ROWS UNBOUNDED PRECEDING) - v.value AS value_before,
         sum(v.value) OVER ()                                                                 AS total_value
    FROM valued v
)
SELECT code,
       name,
       round(qty, 3)                                  AS consumed_qty,
       round(value, 2)                                AS consumption_value,
       round(100 * (value_before + value) / total_value, 1) AS cumulative_pct,
       CASE WHEN value_before < 0.80 * total_value THEN 'A'
            WHEN value_before < 0.95 * total_value THEN 'B'
            ELSE 'C'
       END                                            AS abc_class
  FROM ranked
 ORDER BY value DESC, code;

\echo '-- the same query with the conditions in an aggregate FILTER (the M2 form): the index is not used'
EXPLAIN (ANALYZE, BUFFERS)
SELECT i.ingredient_id,
       coalesce(-sum(m.quantity) FILTER (WHERE m.kind IN ('ORDER_USAGE', 'PREP_OUT')
                                         AND m.moved_at >= timestamptz '2026-01-01 00:00 Europe/Istanbul'
                                         AND m.moved_at <  timestamptz '2027-01-01 00:00 Europe/Istanbul'), 0) AS qty
  FROM ingredient i
  LEFT JOIN stock_movement m ON m.ingredient_id = i.ingredient_id
 WHERE i.batch_yield IS NULL
 GROUP BY i.ingredient_id;

-- ===========================================================================
\echo '== E4. An available index that is not used'
\echo '-- low selectivity: one branch is a quarter of the ledger'
SELECT attname, n_distinct, most_common_vals, most_common_freqs
  FROM pg_stats WHERE schemaname = 'food' AND tablename = 'stock_movement' AND attname = 'branch_id';
EXPLAIN (ANALYZE, BUFFERS)
SELECT sum(quantity) FROM stock_movement WHERE branch_id = 1;
\echo '-- the same index, one stock row: high selectivity, the index is used'
EXPLAIN (ANALYZE, BUFFERS)
SELECT sum(quantity) FROM stock_movement WHERE branch_id = 1 AND ingredient_id = 4;
\echo '-- small table: 138 customers on 4 pages, the expression index is not used'
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, full_name FROM customer WHERE lower(email) = lower('Ayse.Yilmaz@example.com');
\echo '-- the plan the planner rejected, forced for comparison (enable_seqscan off)'
BEGIN;
SET LOCAL enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, full_name FROM customer WHERE lower(email) = lower('Ayse.Yilmaz@example.com');
ROLLBACK;
