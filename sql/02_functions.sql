-- Part H: functions.
--   portions_available(menu_item_id, branch_id)                    [done, needed by v_menu_availability]
--   order_requirements(order_id)  (table function)                 [done, used by place_order]
--   order_total(order_id)                                          [done]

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
