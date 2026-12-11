-- Part H: triggers.
--   1. stock_movement -> branch_stock.on_hand            (BR1, BR6)   [done, needed by the seed]
--   2. customer_order status transitions                  (BR3, BR2)   [done]
--   3. order_line unit price and order subtotal           (BR4, BR9)   [done]
--   4. audit of menu prices and wages                     (BR11)       [done]
--   plus: payments and refunds within their limits        (BR9)
--         only an order in CART can be deleted            (BR10)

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
-- Trigger 1: every stock change is a ledger row; current stock follows it.
-- ---------------------------------------------------------------------------
-- After a movement is inserted, add its signed quantity to the current stock.
-- If the result would be negative, the CHECK on branch_stock.on_hand (BR1)
-- rejects the UPDATE, and with it the INSERT of the movement: the ledger and
-- the current stock can never disagree (BR6).
CREATE FUNCTION trg_stock_movement_apply() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
BEGIN
  UPDATE branch_stock
     SET on_hand = on_hand + NEW.quantity
   WHERE branch_id = NEW.branch_id
     AND ingredient_id = NEW.ingredient_id;
  RETURN NULL;   -- AFTER trigger: the return value is ignored
END $$;

CREATE TRIGGER stock_movement_apply
AFTER INSERT ON stock_movement
FOR EACH ROW EXECUTE FUNCTION trg_stock_movement_apply();

-- The ledger is append-only: a wrong movement is corrected by a new
-- ADJUSTMENT movement, never by editing or deleting history.
CREATE FUNCTION trg_stock_movement_immutable() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'stock movement % cannot be % (the stock ledger is append-only; insert an ADJUSTMENT instead)',
    OLD.movement_id, CASE TG_OP WHEN 'UPDATE' THEN 'updated' ELSE 'deleted' END
    USING ERRCODE = 'restrict_violation';
END $$;

CREATE TRIGGER stock_movement_immutable
BEFORE UPDATE OR DELETE ON stock_movement
FOR EACH ROW EXECUTE FUNCTION trg_stock_movement_immutable();

-- ---------------------------------------------------------------------------
-- Trigger 2: order status moves only along the allowed path (BR3).
-- ---------------------------------------------------------------------------
--   CART -> PLACED -> PREPARING -> ON_THE_WAY -> DELIVERED
--   CART -> CANCELLED, PLACED -> CANCELLED
-- BEFORE trigger: it only decides whether the row may change. An update that
-- keeps the status (for example a new promised time) passes.
CREATE FUNCTION trg_order_status_check() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
DECLARE
  v_allowed boolean;
BEGIN
  IF NEW.status = OLD.status THEN
    RETURN NEW;
  END IF;

  v_allowed := CASE OLD.status
                 WHEN 'CART'       THEN NEW.status IN ('PLACED', 'CANCELLED')
                 WHEN 'PLACED'     THEN NEW.status IN ('PREPARING', 'CANCELLED')
                 WHEN 'PREPARING'  THEN NEW.status = 'ON_THE_WAY'
                 WHEN 'ON_THE_WAY' THEN NEW.status = 'DELIVERED'
                 ELSE false            -- DELIVERED and CANCELLED are final
               END;

  IF NOT v_allowed THEN
    RAISE EXCEPTION 'order %: status cannot change from % to % (allowed: CART -> PLACED -> PREPARING -> ON_THE_WAY -> DELIVERED; CANCELLED only from CART or PLACED)',
      OLD.order_id, OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER order_status_check
BEFORE UPDATE OF status ON customer_order
FOR EACH ROW EXECUTE FUNCTION trg_order_status_check();

-- What a status change does to the stock (BR3, assumption 2):
--   PLACED -> CANCELLED : release the reservation.
--   PLACED -> PREPARING : release the reservation and write one ORDER_USAGE
--                         movement per ingredient; trigger 1 then lowers on_hand.
-- The quantities come from order_requirements, the same function place_order
-- uses to reserve, so release and reservation cannot disagree.
-- Order matters: reserved is lowered BEFORE on_hand. The other way round,
-- on_hand would drop while the reservation is still counted, and the check
-- reserved <= on_hand could fail although the final state is valid.
-- AFTER trigger: it changes other tables, so it runs only once the order row
-- has passed the BEFORE trigger and its own constraints.
CREATE FUNCTION trg_order_status_effects() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
BEGIN
  IF OLD.status = 'PLACED' AND NEW.status IN ('PREPARING', 'CANCELLED') THEN
    UPDATE branch_stock s
       SET reserved = s.reserved - r.required_qty
      FROM order_requirements(NEW.order_id) r
     WHERE s.branch_id     = NEW.branch_id
       AND s.ingredient_id = r.ingredient_id;
  END IF;

  IF OLD.status = 'PLACED' AND NEW.status = 'PREPARING' THEN
    INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at, order_id)
    SELECT NEW.branch_id, r.ingredient_id, 'ORDER_USAGE', -r.required_qty, now(), NEW.order_id
      FROM order_requirements(NEW.order_id) r;
  END IF;

  RETURN NULL;   -- AFTER trigger: the return value is ignored
END $$;

CREATE TRIGGER order_status_effects
AFTER UPDATE OF status ON customer_order
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION trg_order_status_effects();

-- ---------------------------------------------------------------------------
-- Trigger 3: a line keeps its price, the order keeps its subtotal (BR4, BR9).
-- ---------------------------------------------------------------------------
-- 3a. A new line without a price gets the current menu price. It is copied, so
-- a later menu price change does not touch this line (BR4). BEFORE trigger:
-- it fills NEW, and NOT NULL is checked only after BEFORE triggers ran.
CREATE FUNCTION trg_order_line_price() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
BEGIN
  IF NEW.unit_price IS NULL THEN
    SELECT m.menu_price INTO NEW.unit_price
      FROM menu_item m
     WHERE m.menu_item_id = NEW.menu_item_id;
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER order_line_price
BEFORE INSERT ON order_line
FOR EACH ROW EXECUTE FUNCTION trg_order_line_price();

-- 3b. After any line change, the subtotal is recomputed from all lines of the
-- order: subtotal = sum(quantity x unit_price). total follows, because it is a
-- generated column over subtotal, discount and delivery_fee.
-- Recompute, not "add the new line": the result does not depend on what the
-- subtotal was before, so a wrong value cannot carry over, and running the
-- update twice gives the same result (idempotent).
-- OLD is NULL for an INSERT and NEW is NULL for a DELETE, so IN (OLD, NEW)
-- covers every case, including a line moved to another order.
-- SECURITY DEFINER (owner food_admin, sql/05_security.sql): an order clerk
-- edits lines but has no UPDATE on customer_order; only this trigger may set
-- the subtotal.
CREATE FUNCTION trg_order_line_subtotal() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
BEGIN
  UPDATE customer_order o
     SET subtotal = coalesce((SELECT sum(l.quantity * l.unit_price)
                                FROM order_line l
                               WHERE l.order_id = o.order_id), 0)
   WHERE o.order_id IN (OLD.order_id, NEW.order_id);
  RETURN NULL;
END $$;

CREATE TRIGGER order_line_subtotal
AFTER INSERT OR UPDATE OF order_id, quantity, unit_price OR DELETE ON order_line
FOR EACH ROW EXECUTE FUNCTION trg_order_line_subtotal();

-- ---------------------------------------------------------------------------
-- Trigger 4: menu price and wage changes are audited (BR11).
-- ---------------------------------------------------------------------------
-- One function for both tables. Its arguments name the key column and the
-- audited column: audit_change('menu_item_id', 'menu_price').
-- Only the audited column is logged, not the whole row: BR11 asks for the old
-- and new value, and a full row would copy unrelated data into the log.
-- changed_by and changed_at are set to current_user and now() explicitly, so the
-- log does not depend on the column defaults.
CREATE FUNCTION trg_audit_change() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
DECLARE
  v_key_col  text := TG_ARGV[0];
  v_data_col text := TG_ARGV[1];
BEGIN
  INSERT INTO audit_log (table_name, row_key, operation, old_values, new_values, changed_by, changed_at)
  VALUES (TG_TABLE_NAME,
          to_jsonb(OLD) ->> v_key_col,
          TG_OP,
          jsonb_build_object(v_data_col, to_jsonb(OLD) -> v_data_col),
          jsonb_build_object(v_data_col, to_jsonb(NEW) -> v_data_col),
          current_user,
          now());
  RETURN NULL;
END $$;

-- WHEN: an UPDATE that sets the same price again is not a change.
CREATE TRIGGER menu_item_price_audit
AFTER UPDATE OF menu_price ON menu_item
FOR EACH ROW
WHEN (OLD.menu_price IS DISTINCT FROM NEW.menu_price)
EXECUTE FUNCTION trg_audit_change('menu_item_id', 'menu_price');

CREATE TRIGGER employee_wage_audit
AFTER UPDATE OF monthly_wage ON employee
FOR EACH ROW
WHEN (OLD.monthly_wage IS DISTINCT FROM NEW.monthly_wage)
EXECUTE FUNCTION trg_audit_change('employee_id', 'monthly_wage');

-- ---------------------------------------------------------------------------
-- BR9: payments never exceed the order total; refunds never exceed the payment.
-- ---------------------------------------------------------------------------
-- The check reads other rows (the earlier payments), so a CHECK constraint
-- cannot do it. Two sessions could each see room for one more payment and both
-- insert it. Locking the order row first makes the second session wait until
-- the first commits; it then counts the first payment too.
-- SECURITY DEFINER (owner food_admin): FOR UPDATE needs UPDATE privilege on
-- the locked table, which the clerk roles that record payments do not have.
CREATE FUNCTION trg_payment_within_total() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  v_total numeric(10,2);
  v_paid  numeric(10,2);
BEGIN
  SELECT o.total INTO v_total
    FROM customer_order o
   WHERE o.order_id = NEW.order_id
     FOR UPDATE;

  SELECT coalesce(sum(p.amount), 0) INTO v_paid
    FROM payment p
   WHERE p.order_id = NEW.order_id
     AND p.payment_id IS DISTINCT FROM NEW.payment_id;   -- on UPDATE, not the old version of this row

  IF v_paid + NEW.amount > v_total THEN
    RAISE EXCEPTION 'payment of % TRY for order % rejected: already paid % TRY, order total % TRY',
      NEW.amount, NEW.order_id, v_paid, v_total
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER payment_within_total
BEFORE INSERT OR UPDATE OF order_id, amount ON payment
FOR EACH ROW EXECUTE FUNCTION trg_payment_within_total();

-- Refunds are checked per payment: a refund belongs to one payment, so "refunds
-- never exceed what was paid" holds for each payment and therefore for the order.
CREATE FUNCTION trg_refund_within_payment() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = food, pg_temp
AS $$
DECLARE
  v_paid     numeric(10,2);
  v_refunded numeric(10,2);
BEGIN
  SELECT p.amount INTO v_paid
    FROM payment p
   WHERE p.payment_id = NEW.payment_id
     FOR UPDATE;

  SELECT coalesce(sum(r.amount), 0) INTO v_refunded
    FROM refund r
   WHERE r.payment_id = NEW.payment_id
     AND r.refund_id IS DISTINCT FROM NEW.refund_id;

  IF v_refunded + NEW.amount > v_paid THEN
    RAISE EXCEPTION 'refund of % TRY for payment % rejected: already refunded % TRY of % TRY paid',
      NEW.amount, NEW.payment_id, v_refunded, v_paid
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER refund_within_payment
BEFORE INSERT OR UPDATE OF payment_id, amount ON refund
FOR EACH ROW EXECUTE FUNCTION trg_refund_within_payment();

-- ---------------------------------------------------------------------------
-- BR10: only an order still in CART can be deleted; its lines go with it
-- (order_line -> customer_order ON DELETE CASCADE). A placed order is a
-- business document: it is cancelled, not deleted.
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_order_delete_only_cart() RETURNS trigger
LANGUAGE plpgsql
SET search_path = food, pg_temp
AS $$
BEGIN
  IF OLD.status <> 'CART' THEN
    RAISE EXCEPTION 'order % is % and cannot be deleted (only an order in CART can; cancel it instead)',
      OLD.order_id, OLD.status
      USING ERRCODE = 'restrict_violation';
  END IF;
  RETURN OLD;   -- BEFORE DELETE: returning OLD lets the delete go ahead
END $$;

CREATE TRIGGER order_delete_only_cart
BEFORE DELETE ON customer_order
FOR EACH ROW EXECUTE FUNCTION trg_order_delete_only_cart();
