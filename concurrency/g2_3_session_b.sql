-- G2.3 Deadlock: session B. See g2_3_session_a.sql.

-- Step B2 ---------------------------------------------------------------------
SET search_path = food;
\set ON_ERROR_STOP off
SELECT max(o.order_id) AS o2
  FROM customer_order o JOIN customer c USING (customer_id)
 WHERE c.phone = '0500 000 00 03' \gset

-- Step B4 ---------------------------------------------------------------------
BEGIN;
UPDATE branch_stock SET reserved = reserved + 0.250
 WHERE branch_id = 1 AND ingredient_id = (SELECT ingredient_id FROM ingredient WHERE code = 'PIDE-DOUGH');
\echo [B4] B reserved PIDE-DOUGH (row locked)

-- Step B6 ---------------------------------------------------------------------
-- A holds BEEF-MINCE and waits for PIDE-DOUGH, which B holds: a cycle.
-- After deadlock_timeout (1 s) PostgreSQL finds it and aborts one transaction.
UPDATE branch_stock SET reserved = reserved + 0.150
 WHERE branch_id = 1 AND ingredient_id = (SELECT ingredient_id FROM ingredient WHERE code = 'BEEF-MINCE');
\echo [B6] B: second reservation finished (see the line above)

-- Step B8 ---------------------------------------------------------------------
ROLLBACK;
\echo [B8] B rolled back

-- Step B10 --------------------------------------------------------------------
-- place_order locks BEEF-MINCE first, which A holds: B waits here.
BEGIN;
CALL place_order(:o2);
\echo [B10] B placed order :o2

-- Step B12 --------------------------------------------------------------------
ROLLBACK;
\echo [B12] B rolled back
