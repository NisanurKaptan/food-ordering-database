-- Business-rule tests: each prints PASS when the database rejects the change. Runs in a rolled-back transaction.
--   Views (Part F)
--   BR1-BR12: each rule is attacked at least once; PASS means the database refused.
--   Valid operations: placing, cancelling, dispatching, receiving, preparing.
--   G1: two procedures fail halfway and leave no partial change.
--
-- Run: psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/20_tests.sql
-- A test that fails raises an exception, so ON_ERROR_STOP ends the script there.

SET search_path = food;
SET client_min_messages = notice;

BEGIN;

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

-- Valid operation: a planned batch can be edited through the plan board.
DO $$
DECLARE
  v_id integer;
  v_n  integer;
BEGIN
  SELECT min(batch_id) INTO v_id FROM v_planned_prep_batches;
  UPDATE v_planned_prep_batches SET batches = batches + 1 WHERE batch_id = v_id;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'FAIL view: update of planned batch % changed % rows', v_id, v_n;
  END IF;
  RAISE NOTICE 'PASS view: planned batch % edited through v_planned_prep_batches', v_id;
END $$;

-- WITH CHECK OPTION: an update that would move the row out of the view is rejected.
DO $$
DECLARE
  v_id integer;
BEGIN
  SELECT min(batch_id) INTO v_id FROM v_planned_prep_batches;
  UPDATE v_planned_prep_batches SET status = 'CANCELLED' WHERE batch_id = v_id;
  RAISE EXCEPTION 'FAIL view: batch % left v_planned_prep_batches through an update', v_id;
EXCEPTION WHEN with_check_option_violation THEN
  RAISE NOTICE 'PASS view: update rejected: %', SQLERRM;
END $$;

-- WITH CHECK OPTION: an insert of a row the view would not show is rejected.
DO $$
BEGIN
  INSERT INTO v_planned_prep_batches (branch_id, ingredient_id, batches, status, planned_at)
  SELECT 1, ingredient_id, 1, 'CANCELLED', timestamptz '2026-12-31 20:00+03'
    FROM ingredient WHERE batch_yield IS NOT NULL ORDER BY ingredient_id LIMIT 1;
  RAISE EXCEPTION 'FAIL view: a CANCELLED batch was inserted through v_planned_prep_batches';
EXCEPTION WHEN with_check_option_violation THEN
  RAISE NOTICE 'PASS view: insert rejected: %', SQLERRM;
END $$;

-- v_open_orders: with the clock fixed at the end of the sample data, no open
-- order has a negative age.
SET LOCAL food.as_of = '2026-12-31 22:30+03';
DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_bad FROM v_open_orders WHERE age_minutes < 0;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'FAIL view: % open orders have a negative age', v_bad;
  END IF;
  RAISE NOTICE 'PASS view: v_open_orders ages are all >= 0 at food.as_of';
END $$;

-- v_customer_directory shows no e-mail and only the last four phone digits.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'food' AND table_name = 'v_customer_directory'
                AND column_name IN ('email', 'phone')) THEN
    RAISE EXCEPTION 'FAIL view: v_customer_directory exposes email or phone';
  END IF;
  IF EXISTS (SELECT 1 FROM v_customer_directory WHERE phone_masked !~ '^\*{6}[0-9]{4}$') THEN
    RAISE EXCEPTION 'FAIL view: a masked phone shows more than four digits';
  END IF;
  RAISE NOTICE 'PASS view: v_customer_directory hides email and masks phone';
END $$;


-- ===========================================================================
-- Business rules BR1-BR12
-- ===========================================================================
-- The tests do not rely on the wall clock: they open their own courier shifts,
-- campaigns and prep batches relative to now(), and their own CART orders.
-- Orders are created at KDK (branch 1), prep batches at BJK (branch 2).

-- Helper (temporary, dropped with the session): a new CART order at KDK for the
-- first customer with an address in a district KDK serves.
CREATE FUNCTION pg_temp.new_cart(p_items integer[], p_qty integer[], p_campaign integer DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
  v_order integer;
  v_cust  integer;
  v_addr  smallint;
BEGIN
  SELECT a.customer_id, a.address_no INTO v_cust, v_addr
    FROM food.customer_address a
    JOIN food.branch b        ON b.code = 'KDK' AND b.city = a.city
    JOIN food.delivery_zone z ON z.branch_id = b.branch_id AND z.district = a.district
   ORDER BY a.customer_id, a.address_no
   LIMIT 1;
  INSERT INTO food.customer_order (customer_id, address_no, branch_id, campaign_id, created_at)
  VALUES (v_cust, v_addr, 1, p_campaign, now() - interval '5 minutes')
  RETURNING order_id INTO v_order;
  FOR i IN 1 .. array_length(p_items, 1) LOOP
    INSERT INTO food.order_line (order_id, line_no, menu_item_id, quantity)
    VALUES (v_order, i, p_items[i], p_qty[i]);
  END LOOP;
  RETURN v_order;
END $$;

-- An active menu item with at least three ingredients that KDK can cook 8 times.
CREATE FUNCTION pg_temp.cookable_item() RETURNS integer
LANGUAGE sql AS $$
  SELECT m.menu_item_id
    FROM food.menu_item m
   WHERE m.is_active
     AND food.portions_available(m.menu_item_id, 1) >= 8
     AND (SELECT count(*) FROM food.recipe_line r WHERE r.menu_item_id = m.menu_item_id) >= 3
   ORDER BY m.menu_item_id
   LIMIT 1
$$;

-- Open shifts for two KDK couriers, starting a minute ago.
INSERT INTO courier_shift (courier_id, starts_at)
SELECT c.employee_id, now() - interval '1 minute'
  FROM courier c JOIN employee e ON e.employee_id = c.employee_id
 WHERE e.branch_id = 1
 ORDER BY c.employee_id
 LIMIT 2;

-- ---------------------------------------------------------------------------
-- BR1: stock on hand is never negative.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_ing  integer;
  v_on   numeric;
  v_name text;
BEGIN
  SELECT ingredient_id, on_hand INTO v_ing, v_on
    FROM branch_stock WHERE branch_id = 1 AND reserved = 0 AND on_hand > 0
   ORDER BY ingredient_id LIMIT 1;
  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, note)
  VALUES (1, v_ing, 'WASTE', -(v_on + 1), now(), 'test BR1');
  RAISE EXCEPTION 'FAIL BR1: stock of ingredient % went below zero', v_ing;
EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_name = CONSTRAINT_NAME;
  IF v_name <> 'branch_stock_on_hand_not_negative' THEN
    RAISE EXCEPTION 'FAIL BR1: rejected by % instead of the BR1 check', v_name;
  END IF;
  RAISE NOTICE 'PASS BR1: waste of more than on hand rejected (%)', v_name;
END $$;

-- ---------------------------------------------------------------------------
-- BR2: an order is placed only if every ingredient is available; placing reserves.
-- ---------------------------------------------------------------------------
-- Valid operation: placing reserves exactly what order_requirements reports.
DO $$
DECLARE
  v_order  integer := pg_temp.new_cart(ARRAY[pg_temp.cookable_item()], ARRAY[2]);
  v_before numeric;
  v_after  numeric;
  v_need   numeric;
BEGIN
  SELECT sum(reserved) INTO v_before FROM branch_stock WHERE branch_id = 1;
  SELECT sum(required_qty) INTO v_need FROM order_requirements(v_order);
  CALL place_order(v_order);
  SELECT sum(reserved) INTO v_after FROM branch_stock WHERE branch_id = 1;
  IF v_after - v_before <> v_need OR (SELECT status FROM customer_order WHERE order_id = v_order) <> 'PLACED' THEN
    RAISE EXCEPTION 'FAIL BR2 valid: reserved changed by %, expected %', v_after - v_before, v_need;
  END IF;
  RAISE NOTICE 'PASS BR2 valid: order % placed, % reserved', v_order, v_need;
END $$;

-- Attack: an order that needs more than the branch has.
DO $$
DECLARE
  v_order integer := pg_temp.new_cart(ARRAY[pg_temp.cookable_item()], ARRAY[5000]);
BEGIN
  CALL place_order(v_order);
  RAISE EXCEPTION 'FAIL BR2: order % for 5000 portions was placed', v_order;
EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'insufficient stock for ingredient % in KDK: need %' THEN RAISE; END IF;
  RAISE NOTICE 'PASS BR2: %', SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- G1 (place_order): a failure halfway leaves no partial reservation.
-- ---------------------------------------------------------------------------
-- The last ingredient (highest id) is made short. place_order reserves in
-- ingredient_id order, so all earlier ingredients ARE reserved when it fails.
-- The test block's EXCEPTION clause plays the role of the client: the failed
-- CALL is rolled back as a whole, exactly as a client transaction would be.
DO $$
DECLARE
  v_item   integer := pg_temp.cookable_item();
  v_last   integer;
  v_avail  numeric;
  v_order  integer;
  v_before numeric;
  v_after  numeric;
BEGIN
  SELECT max(ingredient_id) INTO v_last FROM recipe_line WHERE menu_item_id = v_item;
  SELECT on_hand - reserved INTO v_avail FROM branch_stock WHERE branch_id = 1 AND ingredient_id = v_last;
  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, note)
  VALUES (1, v_last, 'WASTE', -v_avail, now(), 'test G1: make the last ingredient short');

  v_order := pg_temp.new_cart(ARRAY[v_item], ARRAY[1]);
  SELECT sum(reserved) INTO v_before FROM branch_stock WHERE branch_id = 1;
  BEGIN
    CALL place_order(v_order);
    RAISE EXCEPTION 'FAIL G1 place_order: order % placed without ingredient %', v_order, v_last;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'G1 place_order failed as expected: %', SQLERRM;
  END;
  SELECT sum(reserved) INTO v_after FROM branch_stock WHERE branch_id = 1;
  IF v_after <> v_before OR (SELECT status FROM customer_order WHERE order_id = v_order) <> 'CART' THEN
    RAISE EXCEPTION 'FAIL G1 place_order: reserved % -> %, a partial reservation remains', v_before, v_after;
  END IF;
  RAISE NOTICE 'PASS G1 place_order: reserved unchanged (%), order % still in CART', v_after, v_order;

  -- give the stock back for the tests below
  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, note)
  VALUES (1, v_last, 'ADJUSTMENT', v_avail, now(), 'test G1: undo the waste');
END $$;

-- ---------------------------------------------------------------------------
-- BR3: status path; CANCELLED only from CART or PLACED, releasing reservations.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_order integer;
BEGIN
  SELECT min(order_id) INTO v_order FROM customer_order WHERE status = 'DELIVERED';
  UPDATE customer_order SET status = 'PLACED' WHERE order_id = v_order;
  RAISE EXCEPTION 'FAIL BR3: DELIVERED order % moved back to PLACED', v_order;
EXCEPTION WHEN check_violation THEN
  RAISE NOTICE 'PASS BR3: %', SQLERRM;
END $$;

DO $$
DECLARE
  v_order integer;
BEGIN
  SELECT min(order_id) INTO v_order FROM customer_order WHERE status = 'PREPARING';
  UPDATE customer_order SET status = 'CANCELLED' WHERE order_id = v_order;
  RAISE EXCEPTION 'FAIL BR3: PREPARING order % was cancelled', v_order;
EXCEPTION WHEN check_violation THEN
  RAISE NOTICE 'PASS BR3: %', SQLERRM;
END $$;

-- Valid operation: cancelling a PLACED order gives its reservation back.
DO $$
DECLARE
  v_order  integer := pg_temp.new_cart(ARRAY[pg_temp.cookable_item()], ARRAY[1]);
  v_before numeric;
  v_after  numeric;
BEGIN
  SELECT sum(reserved) INTO v_before FROM branch_stock WHERE branch_id = 1;
  CALL place_order(v_order);
  UPDATE customer_order SET status = 'CANCELLED' WHERE order_id = v_order;
  SELECT sum(reserved) INTO v_after FROM branch_stock WHERE branch_id = 1;
  IF v_after <> v_before THEN
    RAISE EXCEPTION 'FAIL BR3 valid: reserved % before placing, % after cancelling', v_before, v_after;
  END IF;
  RAISE NOTICE 'PASS BR3 valid: order % placed and cancelled, reservation released', v_order;
END $$;

-- ---------------------------------------------------------------------------
-- BR4: a line keeps its unit price, an order keeps its delivery fee.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_item  integer := pg_temp.cookable_item();
  v_order integer;
  v_price numeric;
  v_fee   numeric;
BEGIN
  v_order := pg_temp.new_cart(ARRAY[v_item], ARRAY[1]);   -- line inserted without a price
  CALL place_order(v_order);
  SELECT unit_price INTO v_price FROM order_line WHERE order_id = v_order;
  SELECT delivery_fee INTO v_fee FROM customer_order WHERE order_id = v_order;
  IF v_price <> (SELECT menu_price FROM menu_item WHERE menu_item_id = v_item) THEN
    RAISE EXCEPTION 'FAIL BR4: the line did not get the menu price';
  END IF;

  UPDATE menu_item SET menu_price = menu_price * 2 WHERE menu_item_id = v_item;
  UPDATE delivery_zone z SET delivery_fee = z.delivery_fee + 50
    FROM customer_order o JOIN customer_address a USING (customer_id, address_no)
   WHERE o.order_id = v_order AND z.branch_id = o.branch_id AND z.district = a.district;

  IF (SELECT unit_price FROM order_line WHERE order_id = v_order) <> v_price
     OR (SELECT delivery_fee FROM customer_order WHERE order_id = v_order) <> v_fee THEN
    RAISE EXCEPTION 'FAIL BR4: order % followed a later price or fee change', v_order;
  END IF;
  RAISE NOTICE 'PASS BR4: order % keeps price % and fee % after both changed', v_order, v_price, v_fee;
END $$;

-- ---------------------------------------------------------------------------
-- BR5: at most 3 orders per courier, only during an open shift at the branch.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_courier integer;
  v_other   integer;
  v_order   integer;
  v_n       integer;
BEGIN
  SELECT s.courier_id INTO v_courier FROM courier_shift s
   WHERE s.ends_at IS NULL AND s.starts_at > now() - interval '2 minutes'
   ORDER BY s.courier_id LIMIT 1;

  -- valid operation: dispatch until the courier carries 3
  SELECT count(*) INTO v_n FROM customer_order WHERE courier_id = v_courier AND status = 'ON_THE_WAY';
  FOR i IN 1 .. 3 - v_n LOOP
    v_order := pg_temp.new_cart(ARRAY[pg_temp.cookable_item()], ARRAY[1]);
    CALL place_order(v_order);
    UPDATE customer_order SET status = 'PREPARING' WHERE order_id = v_order;
    CALL dispatch_order(v_order, v_courier);
  END LOOP;
  RAISE NOTICE 'PASS BR5 valid: courier % dispatched up to 3 orders', v_courier;

  v_order := pg_temp.new_cart(ARRAY[pg_temp.cookable_item()], ARRAY[1]);
  CALL place_order(v_order);
  UPDATE customer_order SET status = 'PREPARING' WHERE order_id = v_order;

  BEGIN
    CALL dispatch_order(v_order, v_courier);
    RAISE EXCEPTION 'FAIL BR5: courier % got a fourth order', v_courier;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS BR5: %', SQLERRM;
  END;

  -- a courier of another branch
  SELECT c.employee_id INTO v_other FROM courier c JOIN employee e USING (employee_id)
   WHERE e.branch_id = 2 ORDER BY 1 LIMIT 1;
  BEGIN
    CALL dispatch_order(v_order, v_other);
    RAISE EXCEPTION 'FAIL BR5: courier % of another branch was assigned', v_other;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS BR5: %', SQLERRM;
  END;

  -- a KDK courier without an open shift
  SELECT c.employee_id INTO v_other FROM courier c JOIN employee e USING (employee_id)
   WHERE e.branch_id = 1
     AND NOT EXISTS (SELECT 1 FROM courier_shift s WHERE s.courier_id = c.employee_id
                        AND s.starts_at <= now() AND (s.ends_at IS NULL OR s.ends_at > now()))
   ORDER BY 1 LIMIT 1;
  BEGIN
    CALL dispatch_order(v_order, v_other);
    RAISE EXCEPTION 'FAIL BR5: courier % without an open shift was assigned', v_other;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS BR5: %', SQLERRM;
  END;
END $$;

-- ---------------------------------------------------------------------------
-- BR6: every stock change is a ledger row; current stock = sum of movements.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  UPDATE stock_movement SET quantity = quantity * 2
   WHERE movement_id = (SELECT min(movement_id) FROM stock_movement);
  RAISE EXCEPTION 'FAIL BR6: a stock movement was edited';
EXCEPTION WHEN restrict_violation THEN
  RAISE NOTICE 'PASS BR6: %', SQLERRM;
END $$;

DO $$
BEGIN
  DELETE FROM stock_movement WHERE movement_id = (SELECT min(movement_id) FROM stock_movement);
  RAISE EXCEPTION 'FAIL BR6: a stock movement was deleted';
EXCEPTION WHEN restrict_violation THEN
  RAISE NOTICE 'PASS BR6: %', SQLERRM;
END $$;

-- After every operation of the tests above, the ledger still explains the stock.
DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_bad FROM branch_stock s
   WHERE s.on_hand <> coalesce((SELECT sum(m.quantity) FROM stock_movement m
                                WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id), 0);
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'FAIL BR6: % stock rows differ from the sum of their movements', v_bad;
  END IF;
  RAISE NOTICE 'PASS BR6: every stock row equals the sum of its movements';
END $$;

-- ---------------------------------------------------------------------------
-- BR7 and G1 (complete_prep_batch): all or nothing.
-- ---------------------------------------------------------------------------
-- Valid operation first, then a batch whose last component is short: the
-- PREP_OUT rows written for the earlier components must disappear.
DO $$
DECLARE
  v_prep     integer;
  v_batch    integer;
  v_last     integer;
  v_avail    numeric;
  v_moves    bigint;
  v_on_hand  numeric;
BEGIN
  SELECT p.prepared_id INTO v_prep
    FROM prep_recipe_line p
    LEFT JOIN branch_stock s ON s.branch_id = 2 AND s.ingredient_id = p.component_id
   GROUP BY p.prepared_id
  HAVING count(*) >= 3 AND bool_and(coalesce(s.on_hand - s.reserved, 0) >= p.quantity_per_batch)
   ORDER BY p.prepared_id LIMIT 1;

  INSERT INTO prep_batch (branch_id, ingredient_id, batches, planned_at)
  VALUES (2, v_prep, 1, now() - interval '1 hour') RETURNING batch_id INTO v_batch;
  CALL complete_prep_batch(v_batch);
  IF (SELECT status FROM prep_batch WHERE batch_id = v_batch) <> 'COMPLETED'
     OR (SELECT count(*) FROM stock_movement WHERE batch_id = v_batch)
        <> (SELECT count(*) + 1 FROM prep_recipe_line WHERE prepared_id = v_prep) THEN
    RAISE EXCEPTION 'FAIL BR7 valid: batch % not completed with one movement per component plus one', v_batch;
  END IF;
  RAISE NOTICE 'PASS BR7 valid: batch % completed', v_batch;

  SELECT max(component_id) INTO v_last FROM prep_recipe_line WHERE prepared_id = v_prep;
  SELECT on_hand - reserved INTO v_avail FROM branch_stock WHERE branch_id = 2 AND ingredient_id = v_last;
  IF v_avail > 0 THEN
    INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, note)
    VALUES (2, v_last, 'WASTE', -v_avail, now(), 'test G1: make the last component short');
  END IF;

  INSERT INTO prep_batch (branch_id, ingredient_id, batches, planned_at)
  VALUES (2, v_prep, 1, now() - interval '1 hour') RETURNING batch_id INTO v_batch;
  SELECT count(*) INTO v_moves FROM stock_movement;
  SELECT sum(on_hand) INTO v_on_hand FROM branch_stock WHERE branch_id = 2;
  BEGIN
    CALL complete_prep_batch(v_batch);
    RAISE EXCEPTION 'FAIL BR7: batch % completed without its last component', v_batch;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS BR7: %', SQLERRM;
  END;
  IF (SELECT count(*) FROM stock_movement) <> v_moves
     OR (SELECT sum(on_hand) FROM branch_stock WHERE branch_id = 2) <> v_on_hand
     OR (SELECT status FROM prep_batch WHERE batch_id = v_batch) <> 'PLANNED' THEN
    RAISE EXCEPTION 'FAIL G1 complete_prep_batch: a partial batch remains';
  END IF;
  RAISE NOTICE 'PASS G1 complete_prep_batch: no movement written, stock unchanged, batch % still PLANNED', v_batch;
END $$;

-- ---------------------------------------------------------------------------
-- BR8: a purchase order line is never received beyond the ordered quantity.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_line integer;
  v_rest numeric;
BEGIN
  SELECT l.po_line_id INTO v_line
    FROM po_line l JOIN purchase_order p USING (po_id)
   WHERE p.status = 'ORDERED' AND l.ordered_qty >= 2
   ORDER BY l.po_line_id LIMIT 1;

  CALL receive_purchase_order_line(v_line, 1);                   -- valid: a partial delivery
  RAISE NOTICE 'PASS BR8 valid: line % partly received', v_line;

  SELECT ordered_qty - received_qty INTO v_rest FROM po_line WHERE po_line_id = v_line;
  BEGIN
    CALL receive_purchase_order_line(v_line, v_rest + 0.001);
    RAISE EXCEPTION 'FAIL BR8: line % received beyond its ordered quantity', v_line;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS BR8: %', SQLERRM;
  END;
END $$;

-- The CHECK also holds against a direct UPDATE that bypasses the procedure.
DO $$
BEGIN
  UPDATE po_line SET received_qty = ordered_qty + 1
   WHERE po_line_id = (SELECT min(po_line_id) FROM po_line);
  RAISE EXCEPTION 'FAIL BR8: received_qty above ordered_qty was stored';
EXCEPTION WHEN check_violation THEN
  RAISE NOTICE 'PASS BR8: %', SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- BR9: total = (lines - discount + fee) x 1.20; payments <= total; refunds <= paid.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_bad FROM customer_order WHERE total IS DISTINCT FROM order_total(order_id);
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'FAIL BR9: % orders whose total differs from their lines', v_bad;
  END IF;
  RAISE NOTICE 'PASS BR9: every stored total equals order_total() after all tests above';
END $$;

DO $$
DECLARE
  v_order integer;
BEGIN
  SELECT min(order_id) INTO v_order FROM customer_order WHERE status = 'DELIVERED';
  INSERT INTO payment (order_id, method, amount, paid_at) VALUES (v_order, 'CARD', 0.01, now());
  RAISE EXCEPTION 'FAIL BR9: order % was paid more than its total', v_order;
EXCEPTION WHEN check_violation THEN
  RAISE NOTICE 'PASS BR9: %', SQLERRM;
END $$;

DO $$
DECLARE
  v_payment integer;
BEGIN
  SELECT min(payment_id) INTO v_payment FROM payment;
  INSERT INTO refund (payment_id, amount, refunded_at, reason)
  SELECT payment_id, amount + 0.01, now(), 'test BR9' FROM payment WHERE payment_id = v_payment;
  RAISE EXCEPTION 'FAIL BR9: payment % was refunded more than it paid', v_payment;
EXCEPTION WHEN check_violation THEN
  RAISE NOTICE 'PASS BR9: %', SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- BR10: referenced master data cannot be deleted; a CART order can, with its lines.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY['customer', 'supplier', 'menu_item', 'ingredient'] LOOP
    BEGIN
      CASE v_table
        WHEN 'customer'   THEN DELETE FROM customer   WHERE customer_id   = (SELECT min(customer_id)   FROM customer_order);
        WHEN 'supplier'   THEN DELETE FROM supplier   WHERE supplier_id   = (SELECT min(supplier_id)   FROM purchase_order);
        WHEN 'menu_item'  THEN DELETE FROM menu_item  WHERE menu_item_id  = (SELECT min(menu_item_id)  FROM order_line);
        WHEN 'ingredient' THEN DELETE FROM ingredient WHERE ingredient_id = (SELECT min(ingredient_id) FROM po_line);
      END CASE;
      RAISE EXCEPTION 'FAIL BR10: a referenced % was deleted', v_table;
    EXCEPTION WHEN foreign_key_violation THEN
      RAISE NOTICE 'PASS BR10: referenced % not deleted (%)', v_table, SQLERRM;
    END;
  END LOOP;
END $$;

DO $$
DECLARE
  v_order integer;
BEGIN
  SELECT min(order_id) INTO v_order FROM customer_order WHERE status = 'DELIVERED';
  DELETE FROM customer_order WHERE order_id = v_order;
  RAISE EXCEPTION 'FAIL BR10: DELIVERED order % was deleted', v_order;
EXCEPTION WHEN restrict_violation THEN
  RAISE NOTICE 'PASS BR10: %', SQLERRM;
END $$;

-- Valid operation: a CART order is deleted together with its lines.
DO $$
DECLARE
  v_order integer := pg_temp.new_cart(ARRAY[pg_temp.cookable_item()], ARRAY[1]);
BEGIN
  DELETE FROM customer_order WHERE order_id = v_order;
  IF EXISTS (SELECT 1 FROM order_line WHERE order_id = v_order) THEN
    RAISE EXCEPTION 'FAIL BR10 valid: lines of deleted CART order % remain', v_order;
  END IF;
  RAISE NOTICE 'PASS BR10 valid: CART order % deleted with its lines', v_order;
END $$;

-- ---------------------------------------------------------------------------
-- BR11: menu price and wage changes are logged with old, new, user and time.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_log audit_log%ROWTYPE;
  v_n   bigint;
BEGIN
  SELECT count(*) INTO v_n FROM audit_log;
  UPDATE employee SET monthly_wage = monthly_wage + 1000 WHERE employee_id = 1;
  UPDATE employee SET monthly_wage = monthly_wage WHERE employee_id = 2;     -- not a change
  SELECT * INTO v_log FROM audit_log ORDER BY log_id DESC LIMIT 1;
  IF (SELECT count(*) FROM audit_log) - v_n <> 1
     OR v_log.table_name <> 'employee' OR v_log.row_key <> '1'
     OR (v_log.new_values ->> 'monthly_wage')::numeric - (v_log.old_values ->> 'monthly_wage')::numeric <> 1000
     OR v_log.changed_by <> current_user OR v_log.changed_at <> now() THEN
    RAISE EXCEPTION 'FAIL BR11: audit row % is wrong or missing', to_jsonb(v_log);
  END IF;
  RAISE NOTICE 'PASS BR11: wage change logged: % -> % by %',
    v_log.old_values, v_log.new_values, v_log.changed_by;
END $$;

-- BR12 (phone and e-mail readable only by support_agent and food_admin) is a
-- privilege rule: it is tested with SET ROLE in sql/21_security_tests.sql.

ROLLBACK;
