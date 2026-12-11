-- G2.3 Deadlock: two orders of the same branch placed at the same moment.
-- Session A.
--
-- Both orders need BEEF-MINCE and PIDE-DOUGH at KDK. (The scenario's example
-- is mozzarella and flour; the Lezzet Durağı menu has neither, so the two
-- pide ingredients play their part.)
--
-- Part 1, the deadlock: a naive reservation goes through the ingredients in
-- the order of the order's lines. A's order lists the beef first, B's order
-- the dough first, so they lock the same two stock rows in opposite order.
-- The reservation is written out as two UPDATEs, the statements such a
-- place_order would run.
--
-- Part 2, the fix: food.place_order reserves in ingredient_id order. Both
-- sessions lock BEEF-MINCE (5) before PIDE-DOUGH (59), so the second one
-- waits for the first instead of deadlocking.
--
-- Run: concurrency/run_two_sessions.sh concurrency/g2_3_session_a.sql concurrency/g2_3_session_b.sql
-- Nothing is left behind: both parts end with ROLLBACK, and the test customer
-- and its two CART orders are deleted in the last step.

-- Step A1 ---------------------------------------------------------------------
SET search_path = food;
\set ON_ERROR_STOP off
INSERT INTO customer (full_name, phone, email)
VALUES ('G2 Test Customer', '0500 000 00 03', 'g2.3.test@example.com')
RETURNING customer_id AS cid \gset
INSERT INTO customer_address (customer_id, address_no, label, city, district, street)
VALUES (:cid, 1, 'Home', 'Istanbul', 'Moda', 'Test Sokak 1');
-- Order 1 (A): Kıymalı Pide x 2.  Order 2 (B): Kıymalı Pide x 1.
INSERT INTO customer_order (customer_id, address_no, branch_id) VALUES (:cid, 1, 1)
RETURNING order_id AS o1 \gset
INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
SELECT :o1, 1, menu_item_id, 2 FROM menu_item WHERE code = 'KYM';
INSERT INTO customer_order (customer_id, address_no, branch_id) VALUES (:cid, 1, 1)
RETURNING order_id AS o2 \gset
INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
SELECT :o2, 1, menu_item_id, 1 FROM menu_item WHERE code = 'KYM';
\echo [A1] test orders :o1 (for A) and :o2 (for B) in CART at KDK

-- =============================================================================
-- Part 1: reservation in line order -> deadlock
-- =============================================================================

-- Step A3 ---------------------------------------------------------------------
BEGIN;
UPDATE branch_stock SET reserved = reserved + 0.300
 WHERE branch_id = 1 AND ingredient_id = (SELECT ingredient_id FROM ingredient WHERE code = 'BEEF-MINCE');
\echo [A3] A reserved BEEF-MINCE (row locked)

-- Step A5 ---------------------------------------------------------------------
-- B holds PIDE-DOUGH: A waits for B.
UPDATE branch_stock SET reserved = reserved + 0.500
 WHERE branch_id = 1 AND ingredient_id = (SELECT ingredient_id FROM ingredient WHERE code = 'PIDE-DOUGH');
\echo [A5] A reserved PIDE-DOUGH

-- Step A7 ---------------------------------------------------------------------
ROLLBACK;
\echo [A7] A rolled back (part 1 leaves nothing behind)

-- =============================================================================
-- Part 2: place_order locks in ingredient_id order -> B waits, no deadlock
-- =============================================================================

-- Step A9 ---------------------------------------------------------------------
BEGIN;
CALL place_order(:o1);
\echo [A9] A placed order :o1 and still holds the stock row locks

-- Step A11 --------------------------------------------------------------------
ROLLBACK;
\echo [A11] A rolled back; its locks are released

-- Step A13 --------------------------------------------------------------------
DELETE FROM customer_order WHERE order_id IN (:o1, :o2);
DELETE FROM customer WHERE customer_id = :cid;
\echo [A13] test orders and customer deleted
