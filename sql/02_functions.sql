-- Part H: functions and procedures.
--   Functions
--     portions_available(menu_item_id, branch_id)                  (used by v_menu_availability)
--     order_requirements(order_id)  (table function)               (used by place_order)
--     order_total(order_id)
--   Procedures (SECURITY DEFINER; each CALL is one atomic unit)
--     place_order(order_id)                                        (BR2, BR3, BR4, campaigns)
--     dispatch_order(order_id, courier_id)                         (BR5)
--     receive_purchase_order_line(po_line_id, quantity)            (BR8, BR6)
--     complete_prep_batch(batch_id)                                (BR7, BR6)
--   Helper procedures (not required by the scenario; they let Part I grant
--   no UPDATE on customer_order.status and no write on the stock tables):
--     cancel_order(order_id), start_preparing(order_id), deliver_order(order_id),
--     record_stock_change(branch_id, ingredient_id, kind, quantity, note)

SET search_path = food;

-- Every function below pins its own search_path (SET search_path = food, pg_temp).
-- The bodies name tables without the schema. Without the setting they would be
-- resolved with the CALLER's search_path: a client whose search_path does not
-- contain food gets "relation does not exist", and a caller could put its own
-- schema first and make the function read a fake table of the same name.
-- pg_temp goes last so that a temporary table can never shadow a real one.
-- Cost: a SQL function with a SET clause is not inlined into the calling query;
-- it runs as a separate call per row. For these small lookups that is acceptable.

-- ---------------------------------------------------------------------------
-- portions_available: how many portions of a menu item a branch can still cook
-- ---------------------------------------------------------------------------
-- For each recipe line: available stock (on hand - reserved) / quantity per
-- portion, rounded down. The scarcest ingredient decides, so the result is the
-- minimum over the lines. A missing stock row counts as 0 available.
-- A menu item without recipe lines returns 0: the kitchen cannot check it, so
-- it is not offered.
-- STABLE: the result depends on table contents but not on side effects, so
-- the planner may evaluate it once per row within one statement.
CREATE FUNCTION portions_available(p_menu_item_id integer, p_branch_id integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = food, pg_temp
AS $$
  SELECT coalesce(min(floor(coalesce(s.on_hand - s.reserved, 0) / r.quantity_per_portion)), 0)::integer
    FROM recipe_line r
    LEFT JOIN branch_stock s
           ON s.ingredient_id = r.ingredient_id
          AND s.branch_id     = p_branch_id
   WHERE r.menu_item_id = p_menu_item_id
$$;

-- ---------------------------------------------------------------------------
-- order_requirements: what an order needs, and what its branch has (BR2)
-- ---------------------------------------------------------------------------
-- One row per ingredient that the order's lines need. required_qty adds up
-- recipe quantity x line quantity over all lines, because two dishes can share
-- an ingredient (BR2 speaks of the total need, not of each line alone).
-- available_qty is on hand - reserved in the order's branch; a missing stock
-- row counts as 0.
--
-- The reservations of the order itself are part of reserved. The function is
-- meant for an order in CART, before place_order reserves anything; for a
-- PLACED order available_qty already excludes its own reservation.
--
-- It only reads. Locking the stock rows belongs to place_order: a STABLE
-- function must not have side effects, and FOR UPDATE takes row locks.
-- An unknown order, or an order without lines, returns no rows.
CREATE FUNCTION order_requirements(p_order_id integer)
RETURNS TABLE (ingredient_id   integer,
               ingredient_code text,
               unit            unit_kind,
               required_qty    quantity,
               available_qty   quantity)
LANGUAGE sql STABLE
SET search_path = food, pg_temp
AS $$
  SELECT i.ingredient_id,
         i.code,
         i.unit,
         sum(r.quantity_per_portion * l.quantity)::quantity,
         coalesce(s.on_hand - s.reserved, 0)::quantity
    FROM customer_order o
    JOIN order_line  l ON l.order_id     = o.order_id
    JOIN recipe_line r ON r.menu_item_id = l.menu_item_id
    JOIN ingredient  i ON i.ingredient_id = r.ingredient_id
    LEFT JOIN branch_stock s
           ON s.branch_id     = o.branch_id
          AND s.ingredient_id = r.ingredient_id
   WHERE o.order_id = p_order_id
   GROUP BY i.ingredient_id, i.code, i.unit, s.on_hand, s.reserved
   ORDER BY i.ingredient_id
$$;

-- ---------------------------------------------------------------------------
-- order_total: the BR9 total, recomputed from the lines
-- ---------------------------------------------------------------------------
-- (sum of lines - discount + delivery fee) x 1.20, rounded to the kuruş.
-- customer_order.total is a generated column over the stored subtotal, so it
-- cannot disagree with the subtotal; but the subtotal is kept by a trigger and
-- could. This function does not read the subtotal: it sums the lines itself,
-- so comparing it with customer_order.total checks the trigger (Q8 does the
-- same for all orders at once).
-- Discount and delivery fee are the stored ones: for an order still in CART
-- they are 0 until place_order fills them in.
-- An order without lines has a lines sum of 0; an unknown order returns NULL.
CREATE FUNCTION order_total(p_order_id integer)
RETURNS numeric(10,2)
LANGUAGE sql STABLE
SET search_path = food, pg_temp
AS $$
  SELECT round((coalesce((SELECT sum(l.quantity * l.unit_price)
                            FROM order_line l
                           WHERE l.order_id = o.order_id), 0)
                - o.discount + o.delivery_fee) * 1.20, 2)
    FROM customer_order o
   WHERE o.order_id = p_order_id
$$;

-- ===========================================================================
-- Procedures
-- ===========================================================================
-- Common to all four:
--   * A CALL is one atomic unit. Any RAISE EXCEPTION undoes everything the CALL
--     wrote so far (and the caller's transaction is aborted), so no partial
--     order, reservation, receipt or prep batch can remain (G1).
--   * SECURITY DEFINER: the procedure runs with its owner's privileges. Clerk
--     roles get EXECUTE on it, but no UPDATE on branch_stock or customer_order
--     columns it changes (Part I): they can change balances only this way.
--   * SET search_path = food, pg_temp: with SECURITY DEFINER this is a security
--     setting, not a convenience. Without it, a caller could create a table or
--     function named like ours in a schema of their own, put it first in their
--     search_path, and the procedure would use it with the OWNER's privileges.
--   * Rows are locked before they are checked, so the check and the change see
--     the same data even when other sessions work on the same rows.
--   * Rejections use the default SQLSTATE P0001 (raise_exception) and name the
--     object and the numbers involved.

-- ---------------------------------------------------------------------------
-- place_order: CART -> PLACED, reserving every ingredient (BR2)
-- ---------------------------------------------------------------------------
-- Steps: lock the order; check status, lines, delivery area and campaign;
-- reserve each ingredient; copy the fee and discount; set PLACED.
--
-- Reservation, one ingredient at a time, in ingredient_id order:
--   UPDATE branch_stock SET reserved = reserved + need
--    WHERE ... AND on_hand - reserved >= need
-- The UPDATE locks the stock row and checks availability in one statement. If
-- another session holds the row, this one waits; once it gets the row, it
-- evaluates the WHERE again on the newest version (READ COMMITTED). A
-- separate SELECT followed by an UPDATE would leave a gap between check and
-- change. The fixed ingredient order means two orders that need the same
-- ingredients lock them in the same order, so they cannot deadlock (G2.3).
-- If ingredient 3 of 5 is short, ingredients 1 and 2 are already reserved;
-- the RAISE undoes them together with everything else.
CREATE PROCEDURE place_order(p_order_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  o          customer_order%ROWTYPE;
  v_branch   branch%ROWTYPE;
  v_addr     customer_address%ROWTYPE;
  c          campaign%ROWTYPE;
  v_fee      numeric(10,2);
  v_discount numeric(10,2) := 0;
  v_uses     integer;
  v_item     text;
  v_avail    numeric;
  r          record;
BEGIN
  SELECT * INTO o FROM customer_order WHERE order_id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order % does not exist', p_order_id;
  END IF;
  IF o.status <> 'CART' THEN
    RAISE EXCEPTION 'order % is % and cannot be placed (only an order in CART can)', p_order_id, o.status;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM order_line WHERE order_id = p_order_id) THEN
    RAISE EXCEPTION 'order % has no lines', p_order_id;
  END IF;

  SELECT m.name INTO v_item
    FROM order_line l JOIN menu_item m ON m.menu_item_id = l.menu_item_id
   WHERE l.order_id = p_order_id AND NOT m.is_active
   LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'order %: menu item "%" is no longer on the menu', p_order_id, v_item;
  END IF;

  -- Delivery area: same city as the branch, and a district the branch serves.
  SELECT * INTO v_branch FROM branch WHERE branch_id = o.branch_id;
  SELECT * INTO v_addr   FROM customer_address
   WHERE customer_id = o.customer_id AND address_no = o.address_no;
  IF v_addr.city <> v_branch.city THEN
    RAISE EXCEPTION 'order %: the address is in %, but branch % delivers only within %',
      p_order_id, v_addr.city, v_branch.code, v_branch.city;
  END IF;
  SELECT z.delivery_fee INTO v_fee
    FROM delivery_zone z
   WHERE z.branch_id = o.branch_id AND z.district = v_addr.district;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order %: branch % does not deliver to district %', p_order_id, v_branch.code, v_addr.district;
  END IF;

  -- Campaign. The campaign row is locked so that two orders cannot both take
  -- its last use: the second one waits and then counts the first.
  IF o.campaign_id IS NOT NULL THEN
    SELECT * INTO c FROM campaign WHERE campaign_id = o.campaign_id FOR UPDATE;
    IF now() NOT BETWEEN c.valid_from AND c.valid_to THEN
      RAISE EXCEPTION 'campaign % is valid from % to %, not at %', c.code, c.valid_from, c.valid_to, now();
    END IF;
    SELECT count(*) INTO v_uses
      FROM customer_order
     WHERE campaign_id = c.campaign_id
       AND status NOT IN ('CART', 'CANCELLED');   -- assumption 8, same rule as Q12
    IF v_uses >= c.max_uses THEN
      RAISE EXCEPTION 'campaign % is used up: % of % uses', c.code, v_uses, c.max_uses;
    END IF;
    IF o.subtotal < c.min_subtotal THEN
      RAISE EXCEPTION 'campaign % needs a subtotal of at least % TRY; order % has % TRY',
        c.code, c.min_subtotal, p_order_id, o.subtotal;
    END IF;
    -- Free delivery is stored as a discount equal to the fee (assumption 7).
    v_discount := CASE c.kind
                    WHEN 'PERCENT' THEN round(o.subtotal * c.percent_off / 100, 2)
                    ELSE v_fee
                  END;
  END IF;

  -- Reserve (BR2).
  FOR r IN SELECT * FROM order_requirements(p_order_id) ORDER BY ingredient_id LOOP
    UPDATE branch_stock s
       SET reserved = s.reserved + r.required_qty
     WHERE s.branch_id     = o.branch_id
       AND s.ingredient_id = r.ingredient_id
       AND s.on_hand - s.reserved >= r.required_qty;
    IF NOT FOUND THEN
      SELECT s.on_hand - s.reserved INTO v_avail
        FROM branch_stock s
       WHERE s.branch_id = o.branch_id AND s.ingredient_id = r.ingredient_id;
      RAISE EXCEPTION 'insufficient stock for ingredient % in %: need % %, available % %',
        r.ingredient_code, v_branch.code, r.required_qty, r.unit,
        coalesce(v_avail, 0)::quantity, r.unit;
    END IF;
  END LOOP;

  -- Fee and discount are copied now and never looked up again (BR4).
  -- Trigger 2 checks the CART -> PLACED transition.
  UPDATE customer_order
     SET status       = 'PLACED',
         placed_at    = now(),
         promised_at  = now() + interval '45 minutes',   -- assumption 3, same promise as the seed
         delivery_fee = v_fee,
         discount     = v_discount
   WHERE order_id = p_order_id;

  RAISE NOTICE 'order % placed at %: total % TRY, promised by %',
    p_order_id, v_branch.code, order_total(p_order_id), now() + interval '45 minutes';
END $$;

-- ---------------------------------------------------------------------------
-- dispatch_order: PREPARING -> ON_THE_WAY with a courier (BR5)
-- ---------------------------------------------------------------------------
-- The courier row is locked before the orders they carry are counted. Two
-- dispatchers who assign different orders to the same courier both need this
-- lock, so the second waits until the first commits and then counts its
-- dispatch too. Without the lock both would count 2 and both would assign:
-- a write skew (G2.4), since each changes a different order row.
-- This relies on READ COMMITTED (the default): after waiting, the count runs
-- with a new snapshot. Under REPEATABLE READ the count would still use the
-- snapshot from the start of the transaction and miss the other dispatch.
CREATE PROCEDURE dispatch_order(p_order_id integer, p_courier_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  o               customer_order%ROWTYPE;
  v_order_branch  text;
  v_courier_branch_id integer;
  v_courier_branch    text;
  v_courier_name  text;
  v_carrying      integer;
BEGIN
  SELECT * INTO o FROM customer_order WHERE order_id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order % does not exist', p_order_id;
  END IF;
  IF o.status <> 'PREPARING' THEN
    RAISE EXCEPTION 'order % is % and cannot be dispatched (only an order in PREPARING can)', p_order_id, o.status;
  END IF;

  PERFORM 1 FROM courier WHERE employee_id = p_courier_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'employee % is not a courier', p_courier_id;
  END IF;

  SELECT e.branch_id, b.code, e.full_name
    INTO v_courier_branch_id, v_courier_branch, v_courier_name
    FROM employee e JOIN branch b ON b.branch_id = e.branch_id
   WHERE e.employee_id = p_courier_id;
  SELECT code INTO v_order_branch FROM branch WHERE branch_id = o.branch_id;

  IF v_courier_branch_id <> o.branch_id THEN
    RAISE EXCEPTION 'courier % (%) works for %, but order % is for %',
      p_courier_id, v_courier_name, v_courier_branch, p_order_id, v_order_branch;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM courier_shift s
                  WHERE s.courier_id = p_courier_id
                    AND s.starts_at <= now()
                    AND (s.ends_at IS NULL OR s.ends_at > now())) THEN
    RAISE EXCEPTION 'courier % (%) has no open shift at % now', p_courier_id, v_courier_name, v_courier_branch;
  END IF;

  SELECT count(*) INTO v_carrying
    FROM customer_order
   WHERE courier_id = p_courier_id AND status = 'ON_THE_WAY';
  IF v_carrying >= 3 THEN
    RAISE EXCEPTION 'courier % (%) already carries % orders (at most 3)', p_courier_id, v_courier_name, v_carrying;
  END IF;

  UPDATE customer_order
     SET status = 'ON_THE_WAY', courier_id = p_courier_id, dispatched_at = now()
   WHERE order_id = p_order_id;

  RAISE NOTICE 'order % dispatched with courier % (%), who now carries % orders',
    p_order_id, p_courier_id, v_courier_name, v_carrying + 1;
END $$;

-- ---------------------------------------------------------------------------
-- receive_purchase_order_line: a (partial) delivery of one PO line (BR8, BR6)
-- ---------------------------------------------------------------------------
-- Writes a RECEIPT movement (trigger 1 raises on_hand), raises received_qty,
-- and sets the purchase order to PARTIALLY_RECEIVED or RECEIVED.
-- The line row is locked first, so two deliveries of the same line are
-- checked one after the other against the ordered quantity.
-- The CHECK received_qty <= ordered_qty stays as the last guard; the procedure
-- checks first only to give a clearer message.
CREATE PROCEDURE receive_purchase_order_line(p_po_line_id integer, p_quantity quantity)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  l      po_line%ROWTYPE;
  po     purchase_order%ROWTYPE;
  v_code text;
  v_unit unit_kind;
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'quantity to receive must be positive, got %', p_quantity;
  END IF;

  SELECT * INTO l FROM po_line WHERE po_line_id = p_po_line_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'purchase order line % does not exist', p_po_line_id;
  END IF;
  SELECT * INTO po FROM purchase_order WHERE po_id = l.po_id FOR UPDATE;
  SELECT code, unit INTO v_code, v_unit FROM ingredient WHERE ingredient_id = l.ingredient_id;

  IF po.status IN ('CANCELLED', 'RECEIVED') THEN
    RAISE EXCEPTION 'purchase order % is %; nothing more can be received on it', po.po_id, po.status;
  END IF;
  IF l.received_qty + p_quantity > l.ordered_qty THEN
    RAISE EXCEPTION 'purchase order % line % (%): ordered % %, already received % %, cannot receive % % more',
      l.po_id, l.line_no, v_code, l.ordered_qty, v_unit, l.received_qty, v_unit, p_quantity, v_unit;
  END IF;

  -- A first delivery of an ingredient the branch never stocked needs a stock row.
  INSERT INTO branch_stock (branch_id, ingredient_id)
  VALUES (po.branch_id, l.ingredient_id)
  ON CONFLICT DO NOTHING;

  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, po_id, po_line_no)
  VALUES (po.branch_id, l.ingredient_id, 'RECEIPT', p_quantity, now(), l.po_id, l.line_no);

  UPDATE po_line SET received_qty = received_qty + p_quantity WHERE po_line_id = p_po_line_id;

  UPDATE purchase_order
     SET status = CASE WHEN EXISTS (SELECT 1 FROM po_line x
                                     WHERE x.po_id = l.po_id AND x.received_qty < x.ordered_qty)
                       THEN 'PARTIALLY_RECEIVED'::po_status
                       ELSE 'RECEIVED'::po_status END
   WHERE po_id = l.po_id;

  RAISE NOTICE 'purchase order % line % (%): received % %, now % of % %',
    l.po_id, l.line_no, v_code, p_quantity, v_unit, l.received_qty + p_quantity, l.ordered_qty, v_unit;
END $$;

-- ---------------------------------------------------------------------------
-- complete_prep_batch: N batches consume components and produce stock (BR7)
-- ---------------------------------------------------------------------------
-- For each prep-recipe line: a PREP_OUT movement of quantity_per_batch x N.
-- Then one PREP_IN movement of batch_yield x N of the prepared ingredient.
--
-- Here the stock check is left to the database: the PREP_OUT movement lowers
-- on_hand through trigger 1, and the CHECKs on branch_stock (BR1, and
-- reserved <= on_hand) reject a shortage. Their message names a constraint,
-- not an ingredient, so the PREP_OUT loop runs in a nested BEGIN ... EXCEPTION
-- block:
--   * Entering the block sets an implicit SAVEPOINT.
--   * When a CHECK fails, PostgreSQL rolls back to that savepoint: the PREP_OUT
--     rows already written for earlier components are undone.
--   * The handler still knows the loop variable r (variables are not rolled
--     back), reads the stock as it was, and raises a clear message.
--   * That RAISE leaves the procedure, so the CALL fails as a whole: nothing of
--     the batch remains (BR7, all or nothing).
-- Other errors are re-raised unchanged. A savepoint costs a subtransaction,
-- so the block wraps only the part that can fail this way.
CREATE PROCEDURE complete_prep_batch(p_batch_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  b            prep_batch%ROWTYPE;
  v_ing        ingredient%ROWTYPE;
  v_branch     text;
  v_avail      numeric;
  v_constraint text;
  r            record;
BEGIN
  SELECT * INTO b FROM prep_batch WHERE batch_id = p_batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'prep batch % does not exist', p_batch_id;
  END IF;
  IF b.status <> 'PLANNED' THEN
    RAISE EXCEPTION 'prep batch % is % and cannot be completed (only a PLANNED batch can)', p_batch_id, b.status;
  END IF;
  IF b.planned_at > now() THEN
    RAISE EXCEPTION 'prep batch % is planned for % and cannot be completed before then', p_batch_id, b.planned_at;
  END IF;

  SELECT * INTO v_ing FROM ingredient WHERE ingredient_id = b.ingredient_id;
  SELECT code INTO v_branch FROM branch WHERE branch_id = b.branch_id;
  IF v_ing.batch_yield IS NULL
     OR NOT EXISTS (SELECT 1 FROM prep_recipe_line WHERE prepared_id = b.ingredient_id) THEN
    RAISE EXCEPTION 'ingredient % has no prep recipe and cannot be prepared in batches', v_ing.code;
  END IF;

  BEGIN
    FOR r IN SELECT p.component_id, i.code, i.unit,
                    (p.quantity_per_batch * b.batches)::quantity AS need
               FROM prep_recipe_line p
               JOIN ingredient i ON i.ingredient_id = p.component_id
              WHERE p.prepared_id = b.ingredient_id
              ORDER BY p.component_id
    LOOP
      INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, batch_id)
      VALUES (b.branch_id, r.component_id, 'PREP_OUT', -r.need, now(), b.batch_id);
    END LOOP;
  EXCEPTION
    WHEN check_violation OR foreign_key_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_constraint NOT IN ('branch_stock_on_hand_not_negative',
                              'branch_stock_reserved_within_on_hand',
                              'stock_movement_branch_id_ingredient_id_fkey') THEN   -- no stock row at all
        RAISE;
      END IF;
      SELECT s.on_hand - s.reserved INTO v_avail
        FROM branch_stock s
       WHERE s.branch_id = b.branch_id AND s.ingredient_id = r.component_id;
      RAISE EXCEPTION 'insufficient stock for ingredient % in %: need % %, available % % (prep batch %: % x %)',
        r.code, v_branch, r.need, r.unit, coalesce(v_avail, 0)::quantity, r.unit,
        p_batch_id, b.batches, v_ing.code;
  END;

  INSERT INTO branch_stock (branch_id, ingredient_id)
  VALUES (b.branch_id, b.ingredient_id)
  ON CONFLICT DO NOTHING;

  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, batch_id)
  VALUES (b.branch_id, b.ingredient_id, 'PREP_IN', (v_ing.batch_yield * b.batches)::quantity, now(), b.batch_id);

  UPDATE prep_batch SET status = 'COMPLETED', completed_at = now() WHERE batch_id = p_batch_id;

  RAISE NOTICE 'prep batch % completed in %: % x %, % % added',
    p_batch_id, v_branch, b.batches, v_ing.code, (v_ing.batch_yield * b.batches)::quantity, v_ing.unit;
END $$;

-- ===========================================================================
-- Helper procedures
-- ===========================================================================
-- Why they exist: if a clerk role had UPDATE on customer_order.status, it could
-- move an order from CART to PLACED with a plain UPDATE: trigger 2 allows that
-- transition, and nothing would be reserved. A privilege can allow or deny a
-- column, but not one transition of it. So no clerk role gets UPDATE on the
-- status (Part I); each actor gets EXECUTE on the procedure for its own step.
-- Trigger 2 still checks every transition.

-- Order clerk: cancel an order in CART or PLACED (BR3). Trigger 2's effects
-- release the reservation of a PLACED order.
CREATE PROCEDURE cancel_order(p_order_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  v_status order_status;
BEGIN
  SELECT status INTO v_status FROM customer_order WHERE order_id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order % does not exist', p_order_id;
  END IF;
  IF v_status NOT IN ('CART', 'PLACED') THEN
    RAISE EXCEPTION 'order % is % and cannot be cancelled (only an order in CART or PLACED can)', p_order_id, v_status;
  END IF;
  UPDATE customer_order SET status = 'CANCELLED' WHERE order_id = p_order_id;
  RAISE NOTICE 'order % cancelled (was %)', p_order_id, v_status;
END $$;

-- Kitchen clerk: PLACED -> PREPARING. Trigger 2's effects turn the reservation
-- into ORDER_USAGE movements.
CREATE PROCEDURE start_preparing(p_order_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  v_status order_status;
BEGIN
  SELECT status INTO v_status FROM customer_order WHERE order_id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order % does not exist', p_order_id;
  END IF;
  IF v_status <> 'PLACED' THEN
    RAISE EXCEPTION 'order % is % and cannot go to the kitchen (only a PLACED order can)', p_order_id, v_status;
  END IF;
  UPDATE customer_order SET status = 'PREPARING' WHERE order_id = p_order_id;
  RAISE NOTICE 'order % is being prepared', p_order_id;
END $$;

-- Dispatcher: ON_THE_WAY -> DELIVERED, recording the delivery time.
CREATE PROCEDURE deliver_order(p_order_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  v_status order_status;
BEGIN
  SELECT status INTO v_status FROM customer_order WHERE order_id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'order % does not exist', p_order_id;
  END IF;
  IF v_status <> 'ON_THE_WAY' THEN
    RAISE EXCEPTION 'order % is % and cannot be delivered (only an order ON_THE_WAY can)', p_order_id, v_status;
  END IF;
  UPDATE customer_order SET status = 'DELIVERED', delivered_at = now() WHERE order_id = p_order_id;
  RAISE NOTICE 'order % delivered', p_order_id;
END $$;

-- Kitchen clerk: waste (negative) and stock-count adjustments (either sign).
-- Receipts, order usage and prep movements come only from their procedures.
-- Stock that is reserved for placed orders cannot be written off: on hand may
-- not drop below reserved.
CREATE PROCEDURE record_stock_change(p_branch_id integer, p_ingredient_id integer,
                                     p_kind movement_kind, p_quantity quantity, p_note text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  s       branch_stock%ROWTYPE;
  v_code  text;
  v_unit  unit_kind;
  v_bcode text;
BEGIN
  IF p_kind NOT IN ('WASTE', 'ADJUSTMENT') THEN
    RAISE EXCEPTION 'record_stock_change records WASTE or ADJUSTMENT only, not % (that movement belongs to its own procedure)', p_kind;
  END IF;
  IF p_quantity IS NULL OR p_quantity = 0 OR (p_kind = 'WASTE' AND p_quantity > 0) THEN
    RAISE EXCEPTION 'a % needs a % quantity, got %', p_kind,
      CASE p_kind WHEN 'WASTE' THEN 'negative' ELSE 'non-zero' END, p_quantity;
  END IF;

  SELECT * INTO s FROM branch_stock
   WHERE branch_id = p_branch_id AND ingredient_id = p_ingredient_id FOR UPDATE;
  SELECT code, unit INTO v_code, v_unit FROM ingredient WHERE ingredient_id = p_ingredient_id;
  SELECT code INTO v_bcode FROM branch WHERE branch_id = p_branch_id;
  IF NOT FOUND OR v_code IS NULL THEN
    RAISE EXCEPTION 'branch % or ingredient % does not exist', p_branch_id, p_ingredient_id;
  END IF;
  IF s.branch_id IS NULL THEN
    RAISE EXCEPTION 'branch % has no stock row for ingredient %', v_bcode, v_code;
  END IF;
  IF s.on_hand + p_quantity < s.reserved THEN
    RAISE EXCEPTION 'insufficient stock for ingredient % in %: on hand % %, reserved % %, cannot change by % %',
      v_code, v_bcode, s.on_hand, v_unit, s.reserved, v_unit, p_quantity, v_unit;
  END IF;

  INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, note)
  VALUES (p_branch_id, p_ingredient_id, p_kind, p_quantity, now(), p_note);
  RAISE NOTICE '% of % % for % in %: on hand now % %',
    p_kind, p_quantity, v_unit, v_code, v_bcode, s.on_hand + p_quantity, v_unit;
END $$;
