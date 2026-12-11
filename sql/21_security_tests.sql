-- SET ROLE tests: for every role, actions it may do and actions it may not.
--
-- Run as the build role (it must be able to SET ROLE to every project role):
--   psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/21_security_tests.sql
--
-- A denied action prints "PASS ... denied: permission denied for ...": the
-- permission error is the expected output. It is caught in a DO block so that
-- the script goes on. An action that should be denied but succeeds, or an
-- allowed action that fails, stops the script with FAIL.
-- Everything runs in one transaction that is rolled back.
--
-- One order travels through the roles: the order clerk places it, the kitchen
-- prepares it, the dispatcher sends it out. Its id is passed on in the custom
-- setting test.order_id, which every role may set and read.

SET search_path = food;
SET client_min_messages = notice;

BEGIN;

-- ===========================================================================
-- order_clerk, through its demo login user
-- ===========================================================================
SET LOCAL ROLE demo_order_clerk;

-- Allowed: build a CART order (line without a price) and place it.
DO $$
DECLARE
  v_order integer;
  v_cust  integer;
  v_addr  smallint;
  v_item  integer;
BEGIN
  SELECT a.customer_id, a.address_no INTO v_cust, v_addr
    FROM customer_address a
    JOIN branch b        ON b.code = 'KDK' AND b.city = a.city
    JOIN delivery_zone z ON z.branch_id = b.branch_id AND z.district = a.district
   ORDER BY 1, 2 LIMIT 1;
  SELECT menu_item_id INTO v_item FROM v_menu_availability
   WHERE branch_code = 'KDK' AND portions_available >= 5 ORDER BY menu_item_id LIMIT 1;

  INSERT INTO customer_order (customer_id, address_no, branch_id)
  VALUES (v_cust, v_addr, 1) RETURNING order_id INTO v_order;
  INSERT INTO order_line (order_id, line_no, menu_item_id, quantity) VALUES (v_order, 1, v_item, 1);
  CALL place_order(v_order);
  PERFORM set_config('test.order_id', v_order::text, true);
  RAISE NOTICE 'PASS order_clerk allowed: created and placed order %', v_order;
END $$;

-- Allowed: the customer directory (phone masked, no e-mail).
DO $$
BEGIN
  PERFORM phone_masked FROM v_customer_directory LIMIT 1;
  RAISE NOTICE 'PASS order_clerk allowed: read v_customer_directory';
END $$;

-- Denied (BR12): customers' phone numbers and e-mail addresses.
DO $$
BEGIN
  PERFORM phone, email FROM customer LIMIT 1;
  RAISE EXCEPTION 'FAIL order_clerk read customer.phone';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS order_clerk denied: %', SQLERRM;
END $$;

-- Denied: changing an order status directly (placing must go through place_order).
DO $$
BEGIN
  UPDATE customer_order SET status = 'CANCELLED' WHERE order_id = current_setting('test.order_id')::integer;
  RAISE EXCEPTION 'FAIL order_clerk updated customer_order.status';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS order_clerk denied: %', SQLERRM;
END $$;

-- Denied (BR4): choosing a line's unit price.
DO $$
BEGIN
  INSERT INTO order_line (order_id, line_no, menu_item_id, quantity, unit_price)
  VALUES (current_setting('test.order_id')::integer, 9, 1, 1, 0.01);
  RAISE EXCEPTION 'FAIL order_clerk set unit_price';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS order_clerk denied: %', SQLERRM;
END $$;

-- Denied: the stock balance table.
DO $$
BEGIN
  UPDATE branch_stock SET reserved = 0 WHERE branch_id = 1;
  RAISE EXCEPTION 'FAIL order_clerk updated branch_stock';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS order_clerk denied: %', SQLERRM;
END $$;

-- Why SET search_path matters in a SECURITY DEFINER procedure: the clerk puts
-- a fake branch_stock with plenty of stock in its own temporary schema, first
-- in its search_path. place_order still checks the real food.branch_stock
-- (search_path = food, pg_temp) and refuses 1000 portions.
DO $$
DECLARE
  v_order integer;
BEGIN
  CREATE TEMP TABLE branch_stock (branch_id integer, ingredient_id integer,
                                  on_hand numeric, reserved numeric);
  INSERT INTO pg_temp.branch_stock SELECT 1, i, 1e9, 0 FROM generate_series(1, 100) i;
  PERFORM set_config('search_path', 'pg_temp, food', true);

  INSERT INTO customer_order (customer_id, address_no, branch_id)
  SELECT customer_id, address_no, branch_id FROM customer_order
   WHERE order_id = current_setting('test.order_id')::integer
  RETURNING order_id INTO v_order;
  INSERT INTO order_line (order_id, line_no, menu_item_id, quantity)
  SELECT v_order, 1, menu_item_id, 1000 FROM order_line
   WHERE order_id = current_setting('test.order_id')::integer AND line_no = 1;

  CALL place_order(v_order);
  RAISE EXCEPTION 'FAIL search_path: place_order used the fake branch_stock';
EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
  RAISE NOTICE 'PASS order_clerk: a fake pg_temp.branch_stock is ignored: %', SQLERRM;
END $$;
SET LOCAL search_path = food;

RESET ROLE;

-- ===========================================================================
-- kitchen_clerk, through its demo login user
-- ===========================================================================
SET LOCAL ROLE demo_kitchen_clerk;

-- Allowed: start preparing the order, record waste, read stock.
DO $$
DECLARE
  v_ing integer;
BEGIN
  CALL start_preparing(current_setting('test.order_id')::integer);
  SELECT ingredient_id INTO v_ing FROM v_stock_status
   WHERE branch_code = 'KDK' AND available >= 1 ORDER BY ingredient_id LIMIT 1;
  CALL record_stock_change(1, v_ing, 'WASTE', -0.5, 'test: dropped on the floor');
  RAISE NOTICE 'PASS kitchen_clerk allowed: started preparing, recorded waste of ingredient %', v_ing;
END $$;

-- Denied: writing the stock balance or the ledger directly (BR6).
DO $$
BEGIN
  UPDATE branch_stock SET on_hand = on_hand + 100 WHERE branch_id = 1;
  RAISE EXCEPTION 'FAIL kitchen_clerk updated branch_stock';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS kitchen_clerk denied: %', SQLERRM;
END $$;

DO $$
BEGIN
  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at)
  VALUES (1, 1, 'ADJUSTMENT', 100, now());
  RAISE EXCEPTION 'FAIL kitchen_clerk inserted a stock movement';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS kitchen_clerk denied: %', SQLERRM;
END $$;

-- Denied: customers.
DO $$
BEGIN
  PERFORM 1 FROM customer LIMIT 1;
  RAISE EXCEPTION 'FAIL kitchen_clerk read customer';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS kitchen_clerk denied: %', SQLERRM;
END $$;

RESET ROLE;

-- ===========================================================================
-- dispatcher
-- ===========================================================================
SET LOCAL ROLE dispatcher;

-- Allowed: open a shift for a KDK courier and dispatch the order.
DO $$
DECLARE
  v_courier integer;
BEGIN
  SELECT c.employee_id INTO v_courier
    FROM courier c JOIN employee e ON e.employee_id = c.employee_id
   WHERE e.branch_id = 1 ORDER BY 1 LIMIT 1;
  INSERT INTO courier_shift (courier_id, starts_at) VALUES (v_courier, now() - interval '1 minute');
  CALL dispatch_order(current_setting('test.order_id')::integer, v_courier);
  RAISE NOTICE 'PASS dispatcher allowed: opened a shift, dispatched with courier %', v_courier;
END $$;

-- Denied: wages.
DO $$
BEGIN
  PERFORM monthly_wage FROM employee LIMIT 1;
  RAISE EXCEPTION 'FAIL dispatcher read monthly_wage';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS dispatcher denied: %', SQLERRM;
END $$;

-- Denied: another actor's procedure.
DO $$
BEGIN
  CALL place_order(current_setting('test.order_id')::integer);
  RAISE EXCEPTION 'FAIL dispatcher called place_order';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS dispatcher denied: %', SQLERRM;
END $$;

RESET ROLE;

-- ===========================================================================
-- purchasing_officer
-- ===========================================================================
SET LOCAL ROLE purchasing_officer;

-- Allowed: receive part of an open purchase order line; change an offer price.
DO $$
DECLARE
  v_line integer;
BEGIN
  SELECT l.po_line_id INTO v_line FROM po_line l JOIN purchase_order p USING (po_id)
   WHERE p.status = 'ORDERED' AND l.ordered_qty >= 1 ORDER BY 1 LIMIT 1;
  CALL receive_purchase_order_line(v_line, 0.5);
  UPDATE supplier_offer SET price = price * 1.05
   WHERE (supplier_id, ingredient_id) = (SELECT supplier_id, ingredient_id FROM supplier_offer ORDER BY 1, 2 LIMIT 1);
  RAISE NOTICE 'PASS purchasing_officer allowed: received on line %, changed an offer price', v_line;
END $$;

-- Denied: received_qty without the procedure (BR8).
DO $$
BEGIN
  UPDATE po_line SET received_qty = ordered_qty WHERE po_line_id = (SELECT min(po_line_id) FROM po_line);
  RAISE EXCEPTION 'FAIL purchasing_officer updated po_line.received_qty';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS purchasing_officer denied: %', SQLERRM;
END $$;

-- Denied: deleting a supplier (master data belongs to the administrator).
DO $$
BEGIN
  DELETE FROM supplier WHERE supplier_id = (SELECT max(supplier_id) FROM supplier);
  RAISE EXCEPTION 'FAIL purchasing_officer deleted a supplier';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS purchasing_officer denied: %', SQLERRM;
END $$;

RESET ROLE;

-- ===========================================================================
-- support_agent
-- ===========================================================================
SET LOCAL ROLE support_agent;

-- Allowed (BR12): phone and e-mail.
DO $$
DECLARE
  v_phone text;
  v_email text;
BEGIN
  SELECT phone, email INTO v_phone, v_email FROM customer ORDER BY customer_id LIMIT 1;
  RAISE NOTICE 'PASS support_agent allowed: read phone and e-mail of customer 1 (%...)', left(v_email, 3);
END $$;

-- Denied: menu prices.
DO $$
BEGIN
  UPDATE menu_item SET menu_price = 1 WHERE menu_item_id = 1;
  RAISE EXCEPTION 'FAIL support_agent changed a menu price';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS support_agent denied: %', SQLERRM;
END $$;

RESET ROLE;

-- ===========================================================================
-- food_admin
-- ===========================================================================
SET LOCAL ROLE food_admin;

-- Allowed: change a menu price; the audit row names food_admin (BR11).
DO $$
DECLARE
  v_by text;
BEGIN
  UPDATE menu_item SET menu_price = menu_price + 5 WHERE menu_item_id = 1;
  SELECT changed_by INTO v_by FROM audit_log ORDER BY log_id DESC LIMIT 1;
  IF v_by <> 'food_admin' THEN
    RAISE EXCEPTION 'FAIL food_admin: audit row names % instead of food_admin', v_by;
  END IF;
  RAISE NOTICE 'PASS food_admin allowed: changed a menu price, audited as %', v_by;
END $$;

-- Denied: rewriting the audit log or the stock ledger.
DO $$
BEGIN
  DELETE FROM audit_log;
  RAISE EXCEPTION 'FAIL food_admin deleted the audit log';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS food_admin denied: %', SQLERRM;
END $$;

DO $$
BEGIN
  UPDATE stock_movement SET quantity = 1 WHERE movement_id = 1;
  RAISE EXCEPTION 'FAIL food_admin edited the stock ledger';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS food_admin denied: %', SQLERRM;
END $$;

RESET ROLE;

-- ===========================================================================
-- auditor
-- ===========================================================================
SET LOCAL ROLE auditor;

-- Allowed: read everything, the audit log and confidential columns included.
DO $$
BEGIN
  PERFORM 1 FROM audit_log;
  PERFORM phone FROM customer LIMIT 1;
  PERFORM 1 FROM v_stock_status LIMIT 1;
  RAISE NOTICE 'PASS auditor allowed: read audit_log (% rows), customer, v_stock_status',
    (SELECT count(*) FROM audit_log);
END $$;

-- Denied: any change, and any procedure.
DO $$
BEGIN
  UPDATE customer SET full_name = full_name WHERE customer_id = 1;
  RAISE EXCEPTION 'FAIL auditor updated a customer';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS auditor denied: %', SQLERRM;
END $$;

DO $$
BEGIN
  CALL cancel_order(current_setting('test.order_id')::integer);
  RAISE EXCEPTION 'FAIL auditor called cancel_order';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS auditor denied: %', SQLERRM;
END $$;

RESET ROLE;

-- ===========================================================================
-- PUBLIC: a role with no project role gets nothing
-- ===========================================================================
CREATE ROLE test_outsider NOLOGIN;
SET LOCAL ROLE test_outsider;

DO $$
BEGIN
  PERFORM 1 FROM food.menu_item LIMIT 1;
  RAISE EXCEPTION 'FAIL an outsider read food.menu_item';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'PASS outsider denied: %', SQLERRM;
END $$;

RESET ROLE;

ROLLBACK;
