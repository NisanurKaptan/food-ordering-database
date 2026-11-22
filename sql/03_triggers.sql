-- Part H: triggers.
--   1. stock_movement -> branch_stock.on_hand            (BR1, BR6)   [done, needed by the seed]
--   2. customer_order status transitions                  (BR3)        [Final]
--   3. order_line unit price and order subtotal           (BR4, BR9)   [Final]
--   4. audit of menu prices and wages                     (BR11)       [Final]

SET search_path = food;

-- ---------------------------------------------------------------------------
-- Trigger 1: every stock change is a ledger row; current stock follows it.
-- ---------------------------------------------------------------------------
-- After a movement is inserted, add its signed quantity to the current stock.
-- If the result would be negative, the CHECK on branch_stock.on_hand (BR1)
-- rejects the UPDATE, and with it the INSERT of the movement: the ledger and
-- the current stock can never disagree (BR6).
CREATE FUNCTION trg_stock_movement_apply() RETURNS trigger
LANGUAGE plpgsql AS $$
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
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'stock movement % cannot be % (the stock ledger is append-only; insert an ADJUSTMENT instead)',
    OLD.movement_id, lower(TG_OP)
    USING ERRCODE = 'restrict_violation';
END $$;

CREATE TRIGGER stock_movement_immutable
BEFORE UPDATE OR DELETE ON stock_movement
FOR EACH ROW EXECUTE FUNCTION trg_stock_movement_immutable();
