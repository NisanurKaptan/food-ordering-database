-- G2.4 Write skew: session B. See g2_4_session_a.sql (run in a database copy).

-- Step B2 ---------------------------------------------------------------------
SET search_path = food;
\set ON_ERROR_STOP off
SELECT courier_id AS c, order_b AS o FROM g2_4_plan WHERE part = 1 \gset
BEGIN;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [B2] READ COMMITTED: B counts :n orders for courier :c

-- Step B4 ---------------------------------------------------------------------
-- A different order row than A's: nothing to wait for.
SELECT :n < 3 AS ok \gset
\if :ok
  UPDATE customer_order SET status = 'ON_THE_WAY', courier_id = :c, dispatched_at = now() WHERE order_id = :o;
  \echo [B4] B: :n < 3, order :o assigned to courier :c
\endif

-- Step B6 ---------------------------------------------------------------------
COMMIT;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [B6] B committed; courier :c now carries :n orders

-- Step B8 ---------------------------------------------------------------------
SELECT courier_id AS c, order_b AS o FROM g2_4_plan WHERE part = 2 \gset
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [B8] SERIALIZABLE: B counts :n orders for courier :c

-- Step B10 --------------------------------------------------------------------
SELECT :n < 3 AS ok \gset
\if :ok
  UPDATE customer_order SET status = 'ON_THE_WAY', courier_id = :c, dispatched_at = now() WHERE order_id = :o;
  \echo [B10] B: :n < 3, order :o assigned to courier :c
\endif

-- Step B14 --------------------------------------------------------------------
-- A has committed. B read what A changed and A read what B changed: PostgreSQL
-- cannot put the two in any serial order, so it aborts B.
COMMIT;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [B14] B: COMMIT finished (see the line above); courier :c carries :n orders

-- Step B16 --------------------------------------------------------------------
SELECT courier_id AS c, order_b AS o FROM g2_4_plan WHERE part = 3 \gset
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [B16] REPEATABLE READ: B counts :n orders for courier :c

-- Step B18 --------------------------------------------------------------------
SELECT :n < 3 AS ok \gset
\if :ok
  UPDATE customer_order SET status = 'ON_THE_WAY', courier_id = :c, dispatched_at = now() WHERE order_id = :o;
  \echo [B18] B: :n < 3, order :o assigned to courier :c
\endif

-- Step B20 --------------------------------------------------------------------
COMMIT;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [B20] B committed; courier :c now carries :n orders

-- Step B22 --------------------------------------------------------------------
-- dispatch_order locks the courier row first; A holds it: B waits here.
SELECT courier_id AS c, order_b AS o FROM g2_4_plan WHERE part = 4 \gset
BEGIN;
CALL dispatch_order(:o, :c);
\echo [B22] B: dispatch_order finished (see the line above)

-- Step B24 --------------------------------------------------------------------
ROLLBACK;
\echo [B24] B rolled back
