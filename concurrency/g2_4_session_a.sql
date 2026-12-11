-- G2.4 Write skew: two dispatchers, one courier, BR5. Session A.
--
-- A KDK courier already carries 2 orders. Two dispatchers each assign one more
-- order to them at the same moment. Each checks "carries fewer than 3", sees
-- 2, and assigns. The two transactions change two DIFFERENT order rows, so
-- no row lock makes either wait: the courier ends up with 4 orders.
-- The two orders have no ingredient in common (COLA and WATER), so nothing
-- else in the database links them.
--
-- The naive dispatch is written out as a count and an UPDATE, as a dispatcher
-- application without the procedure would run them.
--   Part 1  READ COMMITTED   -> both succeed, 4 orders (anomaly)
--   Part 2  SERIALIZABLE     -> one transaction is aborted
--   Part 3  REPEATABLE READ  -> both succeed again: snapshot isolation allows write skew
--   Part 4  dispatch_order   -> the courier row lock makes B wait; B sees 3 and is rejected
-- Each part uses its own courier (carrying 2) and its own pair of orders.
--
-- The experiment COMMITS orders and dispatches, and the stock ledger cannot be
-- edited back. So it runs in a copy of the database, which is dropped after:
--   createdb -T cmpe351_food cmpe351_food_g2
--   concurrency/run_two_sessions.sh concurrency/g2_4_session_a.sql concurrency/g2_4_session_b.sql cmpe351_food_g2
--   dropdb cmpe351_food_g2

-- Step A1 ---------------------------------------------------------------------
-- Setup: open shifts for the four KDK couriers, enough orders for each of them
-- to carry 2, and two PREPARING orders per part. The plan goes into the table
-- g2_4_plan (in the copy only), where session B reads its order ids.
SET search_path = food;
\set ON_ERROR_STOP off
SET client_min_messages = warning;
CREATE TABLE g2_4_plan (part integer PRIMARY KEY, courier_id integer, order_a integer, order_b integer);
DO $$
DECLARE
  v_cust  integer;
  v_order integer;
  v_part  integer := 0;
  c       record;
BEGIN
  INSERT INTO customer (full_name, phone, email)
  VALUES ('G2 Test Customer', '0500 000 00 04', 'g2.4.test@example.com')
  RETURNING customer_id INTO v_cust;
  INSERT INTO customer_address (customer_id, address_no, label, city, district, street)
  VALUES (v_cust, 1, 'Home', 'Istanbul', 'Moda', 'Test Sokak 1');

  FOR c IN SELECT co.employee_id
             FROM courier co JOIN employee e ON e.employee_id = co.employee_id
            WHERE e.branch_id = 1 ORDER BY co.employee_id LOOP
    v_part := v_part + 1;
    INSERT INTO courier_shift (courier_id, starts_at) VALUES (c.employee_id, now() - interval '1 minute');
    -- bring the courier to exactly 2 orders on the way
    WHILE (SELECT count(*) FROM customer_order
            WHERE courier_id = c.employee_id AND status = 'ON_THE_WAY') < 2 LOOP
      INSERT INTO customer_order (customer_id, address_no, branch_id) VALUES (v_cust, 1, 1)
      RETURNING order_id INTO v_order;
      INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
      SELECT v_order, 1, menu_item_id, 1 FROM menu_item WHERE code = 'KYM';
      CALL place_order(v_order);
      CALL start_preparing(v_order);
      CALL dispatch_order(v_order, c.employee_id);
    END LOOP;
    -- two orders waiting in the kitchen: one COLA, one WATER
    INSERT INTO g2_4_plan (part, courier_id) VALUES (v_part, c.employee_id);
    FOR i IN 1 .. 2 LOOP
      INSERT INTO customer_order (customer_id, address_no, branch_id) VALUES (v_cust, 1, 1)
      RETURNING order_id INTO v_order;
      INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
      SELECT v_order, 1, menu_item_id, 1 FROM menu_item WHERE code = CASE i WHEN 1 THEN 'KOL' ELSE 'SU' END;
      CALL place_order(v_order);
      CALL start_preparing(v_order);
      IF i = 1 THEN
        UPDATE g2_4_plan SET order_a = v_order WHERE part = v_part;
      ELSE
        UPDATE g2_4_plan SET order_b = v_order WHERE part = v_part;
      END IF;
    END LOOP;
  END LOOP;
END $$;
SET client_min_messages = notice;
SELECT p.part, p.courier_id, p.order_a, p.order_b,
       (SELECT count(*) FROM customer_order o WHERE o.courier_id = p.courier_id AND o.status = 'ON_THE_WAY') AS carrying
  FROM g2_4_plan p ORDER BY part;

-- =============================================================================
-- Part 1: READ COMMITTED
-- =============================================================================

-- Step A3 ---------------------------------------------------------------------
SELECT courier_id AS c, order_a AS o FROM g2_4_plan WHERE part = 1 \gset
BEGIN;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [A3] READ COMMITTED: A counts :n orders for courier :c

-- Step A5 ---------------------------------------------------------------------
SELECT :n < 3 AS ok \gset
\if :ok
  UPDATE customer_order SET status = 'ON_THE_WAY', courier_id = :c, dispatched_at = now() WHERE order_id = :o;
  \echo [A5] A: :n < 3, order :o assigned to courier :c
\endif

-- Step A7 ---------------------------------------------------------------------
COMMIT;
\echo [A7] A committed

-- =============================================================================
-- Part 2: SERIALIZABLE
-- =============================================================================

-- Step A9 ---------------------------------------------------------------------
SELECT courier_id AS c, order_a AS o FROM g2_4_plan WHERE part = 2 \gset
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [A9] SERIALIZABLE: A counts :n orders for courier :c

-- Step A11 --------------------------------------------------------------------
SELECT :n < 3 AS ok \gset
\if :ok
  UPDATE customer_order SET status = 'ON_THE_WAY', courier_id = :c, dispatched_at = now() WHERE order_id = :o;
  \echo [A11] A: :n < 3, order :o assigned to courier :c
\endif

-- Step A13 --------------------------------------------------------------------
COMMIT;
\echo [A13] A: COMMIT finished (see the line above)

-- =============================================================================
-- Part 3: REPEATABLE READ
-- =============================================================================

-- Step A15 --------------------------------------------------------------------
SELECT courier_id AS c, order_a AS o FROM g2_4_plan WHERE part = 3 \gset
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) AS n FROM customer_order WHERE courier_id = :c AND status = 'ON_THE_WAY' \gset
\echo [A15] REPEATABLE READ: A counts :n orders for courier :c

-- Step A17 --------------------------------------------------------------------
SELECT :n < 3 AS ok \gset
\if :ok
  UPDATE customer_order SET status = 'ON_THE_WAY', courier_id = :c, dispatched_at = now() WHERE order_id = :o;
  \echo [A17] A: :n < 3, order :o assigned to courier :c
\endif

-- Step A19 --------------------------------------------------------------------
COMMIT;
\echo [A19] A committed

-- =============================================================================
-- Part 4: the fix, dispatch_order (READ COMMITTED, courier row locked)
-- =============================================================================

-- Step A21 --------------------------------------------------------------------
SELECT courier_id AS c, order_a AS o FROM g2_4_plan WHERE part = 4 \gset
BEGIN;
CALL dispatch_order(:o, :c);
\echo [A21] A dispatched order :o and holds the courier row lock

-- Step A23 --------------------------------------------------------------------
COMMIT;
\echo [A23] A committed

-- Step A25 --------------------------------------------------------------------
SELECT p.part, p.courier_id,
       (SELECT count(*) FROM customer_order o WHERE o.courier_id = p.courier_id AND o.status = 'ON_THE_WAY') AS carrying
  FROM g2_4_plan p ORDER BY part;
\echo [A25] BR5 allows at most 3
