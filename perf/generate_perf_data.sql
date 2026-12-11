-- Performance data: 320,000 extra historic rows in food.stock_movement.
-- Not part of build.sh. Run after a build, as the build role:
--   psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f perf/generate_perf_data.sql
-- Rebuild (./build.sh) to remove it again.
--
-- What the rows are: two years of history before the sample data
-- (1 January 2024 - 31 December 2025), as an old system would hand it over:
-- 160,000 stock counts that found more than the books said (ADJUSTMENT, +q),
-- each followed an hour later by the disposal of the same amount (WASTE, -q).
--
-- Why pairs that cancel out: every row passes trigger 1 like any other movement,
-- so branch_stock.on_hand stays equal to the sum of the ledger (BR6) and never
-- goes below zero (the + row always comes first). The current stock, and
-- therefore the answer of every one of the 20 queries, stays the same: the
-- extra rows change how much the queries have to read, not what they return.
-- Q7 and Q18 look only at 2026 and at usage movements, which these rows are not.
--
-- The kinds matter for the index experiments in sql/07_indexes.sql: only
-- WASTE and ADJUSTMENT need no source document, and they are exactly the rows
-- that the partial index on consumption movements leaves out.

SET search_path = food;
\timing on

BEGIN;

SELECT setseed(0.351);   -- the same rows on every run

INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, note)
SELECT s.branch_id,
       s.ingredient_id,
       k.kind,
       CASE k.kind WHEN 'ADJUSTMENT' THEN p.qty ELSE -p.qty END,
       p.counted_at + CASE k.kind WHEN 'ADJUSTMENT' THEN interval '0' ELSE interval '1 hour' END,
       CASE k.kind WHEN 'ADJUSTMENT' THEN 'historic stock count (perf data)'
                   ELSE 'historic disposal (perf data)' END
  FROM (SELECT g AS pair_no,
               -- one of the 252 stock rows, spread evenly
               1 + (g * 7919) % 252 AS stock_no,
               round((0.1 + random() * 4.9)::numeric, 3) AS qty,
               -- opening hours 09:00-22:00 on a random day of 2024-2025
               timestamptz '2024-01-01 09:00 Europe/Istanbul'
                 + (floor(random() * 731) || ' days')::interval
                 + (floor(random() * 13 * 60) || ' minutes')::interval AS counted_at
          FROM generate_series(1, 160000) g) p
  JOIN (SELECT branch_id, ingredient_id,
               row_number() OVER (ORDER BY branch_id, ingredient_id) AS stock_no
          FROM branch_stock) s USING (stock_no)
 CROSS JOIN (VALUES (1, 'ADJUSTMENT'::movement_kind), (2, 'WASTE'::movement_kind)) AS k(ord, kind)
 ORDER BY p.pair_no, k.ord;   -- + before -: on hand never drops below zero

COMMIT;

-- Fresh statistics, so that the planner knows the table grew (Part F asks
-- for ANALYZE before the measurements).
ANALYZE stock_movement;

SELECT kind,
       count(*)                    AS rows,
       min(moved_at)::date         AS first_day,
       max(moved_at)::date         AS last_day
  FROM stock_movement
 GROUP BY kind
 ORDER BY kind;

-- The ledger still explains the stock (BR6).
SELECT count(*) AS stock_rows_differing_from_ledger
  FROM branch_stock s
 WHERE s.on_hand <> (SELECT coalesce(sum(m.quantity), 0) FROM stock_movement m
                      WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id);
