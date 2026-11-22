-- Part H: functions.
--   portions_available(menu_item_id, branch_id)                    [done, needed by v_menu_availability]
--   order_requirements(order_id)  (table function)                 [Final]
--   order_total(order_id)                                          [Final]

SET search_path = food;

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
LANGUAGE sql STABLE AS $$
  SELECT coalesce(min(floor(coalesce(s.on_hand - s.reserved, 0) / r.quantity_per_portion)), 0)::integer
    FROM recipe_line r
    LEFT JOIN branch_stock s
           ON s.ingredient_id = r.ingredient_id
          AND s.branch_id     = p_branch_id
   WHERE r.menu_item_id = p_menu_item_id
$$;
