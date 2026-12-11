-- Part F: indexes. The measurements (EXPLAIN ANALYZE before and after, with the
-- performance data loaded) are made by perf/explain_experiments.sql and
-- recorded with their plans in docs/performance.md.
--
-- Already there without this file: every PRIMARY KEY and UNIQUE constraint has
-- its own index (for example order_line (order_id, line_no) serves the joins
-- from an order to its lines). PostgreSQL does NOT index foreign keys on its
-- own; the referencing side gets an index only when it is created here.
--
-- Every index costs on every INSERT into its table, and stock_movement is the
-- table that grows fastest. So the ledger gets two indexes, each with a query
-- that needs it, and no "just in case" index.

SET search_path = food;

-- ---------------------------------------------------------------------------
-- 1. Foreign key and composite: stock_movement (branch_id, ingredient_id, moved_at)
-- ---------------------------------------------------------------------------
-- (branch_id, ingredient_id) is the foreign key to branch_stock. Joining a
-- stock row to its movements is the most common access to the ledger: the
-- BR6 consistency check (sum of movements per stock row), Q7 (last use of an
-- ingredient in a branch), the seed's own checks.
-- Column order:
--   * branch_id, ingredient_id first: these are compared with "=", so the
--     index finds the start of one stock row's movements directly.
--   * moved_at last: it is compared with a range ("> data end - 90 days") or
--     wanted in order (max, history). Within one (branch, ingredient) the
--     entries are already sorted by time, so a range or a max reads only the
--     end of that group.
--   * The reverse order (moved_at first) would serve a time range over all
--     stock rows, but could not jump to one stock row.
-- The index also enforces nothing; it only speeds up reads.
CREATE INDEX stock_movement_branch_ingredient_time_idx
    ON stock_movement (branch_id, ingredient_id, moved_at);

-- ---------------------------------------------------------------------------
-- 2. Partial: consumption movements only
-- ---------------------------------------------------------------------------
-- Q18 (ABC classification) and Q7 read only ORDER_USAGE and PREP_OUT rows.
-- Those are about 13 % of the ledger with the performance data loaded; the
-- rest are receipts, waste, adjustments and prep output. A partial index
-- stores only the rows its WHERE clause accepts, so it is small and is not
-- even touched when a WASTE or ADJUSTMENT row is inserted.
-- INCLUDE (quantity): the quantity is stored in the index leaf, so Q18 can sum
-- it from the index alone (an index-only scan) without visiting the table.
-- The planner uses a partial index only if the query's own condition implies
-- the index's WHERE; Q18 therefore names the kinds in its join condition.
CREATE INDEX stock_movement_consumption_idx
    ON stock_movement (ingredient_id, moved_at)
    INCLUDE (quantity)
    WHERE kind IN ('ORDER_USAGE', 'PREP_OUT');

-- ---------------------------------------------------------------------------
-- 3. Expression: customer (lower(email))  -- defined in sql/01_schema.sql
-- ---------------------------------------------------------------------------
-- customer_email_lower_key is created with the table, because it is also a
-- constraint: two customers may not register the same address in different
-- case. It is an expression index: an index on email itself could not serve
-- WHERE lower(email) = lower($1), the lookup a support agent makes with the
-- address a caller spells out. With 138 customers on 4 pages the planner still
-- reads the table instead; docs/performance.md (E4) shows why.
