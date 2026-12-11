-- Demo 1 (video): the call centre places an order, as the login demo_order_clerk.
--   psql -X -d cmpe351_food -U demo_order_clerk -f demo/demo_1_order_clerk.sql
--
-- Shows: procedure place_order (success, and a shortage that changes nothing),
-- the triggers that fill the price and the subtotal, and one denied permission
-- (BR12: an order clerk may not read customer phone numbers).
-- It commits a real order in CART -> PLACED; ./build.sh puts the data back.

\set ON_ERROR_STOP off
SET search_path = food;
\pset footer off
\pset pager off
-- When run by demo/run_demo.sh (psql -v demo_pause=1), stop after each block
-- so the viewer can read it: wait for Enter, or with -v demo_sleep=N sleep N
-- seconds (run_demo.sh --auto). Run alone, the script does not stop.
\if :{?demo_pause}
\else
  \set demo_pause 0
\endif
SELECT current_user AS logged_in_as;

\echo
\echo '=== 1. A cart for customer 1 at KDK: 2 x Kiymali Pide ============================'
INSERT INTO customer_order (customer_id, address_no, branch_id)
VALUES (1, 2, 1) RETURNING order_id AS o \gset
INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
SELECT :o, 1, menu_item_id, 2 FROM menu_item WHERE code = 'KYM';
-- unit_price was filled by trigger order_line_price, subtotal by order_line_subtotal
SELECT l.line_no, m.name, l.quantity, l.unit_price, o.subtotal, o.status
  FROM order_line l JOIN menu_item m USING (menu_item_id) JOIN customer_order o USING (order_id)
 WHERE l.order_id = :o;

\echo '--- stock of the pide ingredients at KDK before placing'
SELECT i.code, s.on_hand, s.reserved, s.on_hand - s.reserved AS available
  FROM branch_stock s JOIN ingredient i USING (ingredient_id)
 WHERE s.branch_id = 1 AND i.code IN ('BEEF-MINCE', 'PIDE-DOUGH') ORDER BY i.code;

\if :demo_pause
  \if :{?demo_sleep}
    SELECT pg_sleep(:demo_sleep) \g /dev/null
  \else
    \prompt '                                              [Enter: next step] ' dummy
  \endif
\endif
\echo
\echo '=== 2. CALL place_order ============================================================'
CALL place_order(:o);
SELECT order_id, status, subtotal, delivery_fee, discount, total, promised_at::time(0)
  FROM customer_order WHERE order_id = :o;
\echo '--- reserved went up by what the order needs (BR2)'
SELECT i.code, s.on_hand, s.reserved, s.on_hand - s.reserved AS available
  FROM branch_stock s JOIN ingredient i USING (ingredient_id)
 WHERE s.branch_id = 1 AND i.code IN ('BEEF-MINCE', 'PIDE-DOUGH') ORDER BY i.code;

\if :demo_pause
  \if :{?demo_sleep}
    SELECT pg_sleep(:demo_sleep) \g /dev/null
  \else
    \prompt '                                              [Enter: next step] ' dummy
  \endif
\endif
\echo
\echo '=== 3. A cart for 500 pides: place_order must refuse it and change nothing ========='
INSERT INTO customer_order (customer_id, address_no, branch_id)
VALUES (1, 2, 1) RETURNING order_id AS big \gset
INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
SELECT :big, 1, menu_item_id, 500 FROM menu_item WHERE code = 'KYM';
CALL place_order(:big);
SELECT order_id, status FROM customer_order WHERE order_id = :big;
SELECT i.code, s.reserved
  FROM branch_stock s JOIN ingredient i USING (ingredient_id)
 WHERE s.branch_id = 1 AND i.code IN ('BEEF-MINCE', 'PIDE-DOUGH') ORDER BY i.code;
DELETE FROM customer_order WHERE order_id = :big;   -- a CART order may be deleted (BR10)

\if :demo_pause
  \if :{?demo_sleep}
    SELECT pg_sleep(:demo_sleep) \g /dev/null
  \else
    \prompt '                                              [Enter: next step] ' dummy
  \endif
\endif
\echo
\echo '=== 4. Denied: an order clerk may not read phone numbers (BR12) ===================='
SELECT full_name, phone FROM customer WHERE customer_id = 1;
\echo '--- the directory view is what the order clerk uses instead'
SELECT customer_id, full_name, phone_masked FROM v_customer_directory WHERE customer_id = 1;
\echo '--- and the status cannot be set by hand, only by the procedures'
UPDATE customer_order SET status = 'DELIVERED' WHERE order_id = :o;
