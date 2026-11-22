-- Part E: the 20 scenario queries. Not part of build.sh.
-- Each query is a single SELECT (CTEs allowed). The comment above each one
-- states the business question and the number of rows it returns on the
-- sample data built by build.sh.
--
-- Run: psql -X -d cmpe351_food -f sql/10_queries.sql

SET search_path = food;

-- ---------------------------------------------------------------------------
-- Q1. Every menu item with its number of recipe lines, its food cost per
--     portion (preferred-supplier prices) and that cost as a percentage of its
--     menu price.
--     Expected rows: 32 (every menu item, inactive ones included).
--
--     An ingredient is priced at its preferred supplier's price. Five prepared
--     ingredients (e.g. KOFTE-MIX) have no supplier: they are only made in the
--     kitchen. The recursive CTE replaces such an ingredient by its prep-recipe
--     components (quantity per batch / batch yield), at any depth, until every
--     row is an ingredient with a price.
-- ---------------------------------------------------------------------------
WITH RECURSIVE preferred_price AS (
  SELECT ingredient_id, price
    FROM supplier_offer
   WHERE is_preferred
),
expanded (menu_item_id, ingredient_id, qty) AS (
  -- start: the recipe of one portion. The cast is needed: quantity_per_portion
  -- has the domain type quantity, but the arithmetic in the recursive step
  -- yields plain numeric, and both terms must have exactly the same type.
  SELECT menu_item_id, ingredient_id, quantity_per_portion::numeric
    FROM recipe_line
  UNION ALL
  -- step: an ingredient without a supplier is replaced by its components
  SELECT e.menu_item_id, p.component_id, e.qty * p.quantity_per_batch / i.batch_yield
    FROM expanded e
    JOIN ingredient i       ON i.ingredient_id = e.ingredient_id
    JOIN prep_recipe_line p ON p.prepared_id   = e.ingredient_id
   WHERE NOT EXISTS (SELECT 1 FROM preferred_price pp WHERE pp.ingredient_id = e.ingredient_id)
),
cost AS (
  SELECT e.menu_item_id, sum(e.qty * pp.price) AS food_cost
    FROM expanded e
    JOIN preferred_price pp ON pp.ingredient_id = e.ingredient_id
   GROUP BY e.menu_item_id
)
SELECT m.code,
       m.name,
       m.menu_price,
       (SELECT count(*) FROM recipe_line r WHERE r.menu_item_id = m.menu_item_id) AS recipe_lines,
       round(c.food_cost, 2)                                                     AS food_cost_per_portion,
       round(100 * c.food_cost / m.menu_price, 1)                                AS food_cost_pct
  FROM menu_item m
  LEFT JOIN cost c ON c.menu_item_id = m.menu_item_id
 ORDER BY food_cost_pct DESC NULLS LAST, m.code;

-- ---------------------------------------------------------------------------
-- Q2. Ingredients whose available stock in any branch is below their reorder
--     level, with the branch, the preferred supplier and its lead time.
--     Expected rows: 32 (one per ingredient and branch below its level; the
--     data ends on a busy evening, and 24 of them already have an open PO).
--
--     "Available" is on hand - reserved, as in v_stock_status. A prepared
--     ingredient with no supplier shows NULL supplier columns: the kitchen
--     makes it in a prep batch instead of ordering it (LEFT JOIN).
-- ---------------------------------------------------------------------------
SELECT s.branch_code,
       s.ingredient_code,
       s.ingredient_name,
       s.unit,
       s.available,
       s.reorder_level,
       sup.name          AS preferred_supplier,
       o.lead_time_days
  FROM v_stock_status s
  LEFT JOIN supplier_offer o ON o.ingredient_id = s.ingredient_id AND o.is_preferred
  LEFT JOIN supplier sup     ON sup.supplier_id = o.supplier_id
 WHERE s.below_reorder
 ORDER BY s.branch_code, s.ingredient_code;

-- ---------------------------------------------------------------------------
-- Q3. Customers who have never placed an order (orders still in CART do not
--     count) — once with LEFT JOIN ... IS NULL and once with NOT EXISTS.
--     Expected rows: 27 for each version.
--
--     "Placed" means placed_at IS NOT NULL. This also covers a CART order that
--     was cancelled before it was placed: it has no placed_at either.
--     (On the sample data every CANCELLED order was placed first.)
-- ---------------------------------------------------------------------------

-- Q3a. LEFT JOIN ... IS NULL. The placed_at filter must be in the ON clause:
--      in the WHERE clause it would remove the NULL-extended rows and turn
--      the outer join back into an inner join.
SELECT c.customer_id, c.full_name, c.created_at
  FROM customer c
  LEFT JOIN customer_order o
         ON o.customer_id = c.customer_id
        AND o.placed_at IS NOT NULL
 WHERE o.order_id IS NULL
 ORDER BY c.customer_id;

-- Q3b. NOT EXISTS: one probe per customer; it stops at the first placed order.
SELECT c.customer_id, c.full_name, c.created_at
  FROM customer c
 WHERE NOT EXISTS (SELECT 1
                     FROM customer_order o
                    WHERE o.customer_id = c.customer_id
                      AND o.placed_at IS NOT NULL)
 ORDER BY c.customer_id;

-- ---------------------------------------------------------------------------
-- Q4. Net sales per month for 2026, with the number of delivered orders and
--     the average basket value.
--     Expected rows: 12.
--
--     Same definitions as v_monthly_sales: only DELIVERED orders, month of
--     placed_at in Europe/Istanbul time, net sales = lines - campaign discount
--     (no VAT, no delivery fee). The average is computed from all orders of
--     the month, not as an average of the branches' averages, because the
--     branches have different numbers of orders.
-- ---------------------------------------------------------------------------
SELECT to_char(date_trunc('month', o.placed_at AT TIME ZONE 'Europe/Istanbul'), 'YYYY-MM') AS month,
       count(*)                                AS delivered_orders,
       sum(o.subtotal - o.discount)            AS net_sales,
       round(avg(o.subtotal - o.discount), 2)  AS avg_basket
  FROM customer_order o
 WHERE o.status = 'DELIVERED'
   AND o.placed_at >= timestamptz '2026-01-01 00:00 Europe/Istanbul'
   AND o.placed_at <  timestamptz '2027-01-01 00:00 Europe/Istanbul'
 GROUP BY 1
 ORDER BY 1;

-- ---------------------------------------------------------------------------
-- Q5. The top 3 menu items by quantity sold in each branch.
--     Expected rows: 13 (3 per branch, plus one: in BJK, Adana Kebap and Kola
--     tie for third place with 236 portions each, and RANK keeps both).
--
--     Sold = on a DELIVERED order, as in Q4. RANK gives tied items the same
--     rank, so a tie at the cut-off returns more than 3 rows instead of
--     dropping one of the tied items at random, as ROW_NUMBER would.
-- ---------------------------------------------------------------------------
WITH sold AS (
  SELECT o.branch_id, l.menu_item_id, sum(l.quantity) AS qty_sold
    FROM order_line l
    JOIN customer_order o ON o.order_id = l.order_id
   WHERE o.status = 'DELIVERED'
   GROUP BY o.branch_id, l.menu_item_id
),
ranked AS (
  SELECT s.*, rank() OVER (PARTITION BY s.branch_id ORDER BY s.qty_sold DESC) AS rnk
    FROM sold s
)
SELECT b.code AS branch_code, r.rnk, m.code AS menu_item_code, m.name AS menu_item_name, r.qty_sold
  FROM ranked r
  JOIN branch    b ON b.branch_id    = r.branch_id
  JOIN menu_item m ON m.menu_item_id = r.menu_item_id
 WHERE r.rnk <= 3
 ORDER BY b.code, r.rnk, m.code;

-- ---------------------------------------------------------------------------
-- Q6. Couriers whose average review rating is above the average rating of
--     all reviews.
--     Expected rows: 7 (of 16 couriers; the overall average is 4.098).
--
--     A review belongs to an order, and the order names its courier. The
--     subquery in HAVING is uncorrelated, so PostgreSQL computes it once.
--     The overall average is over all reviews, not the average of the
--     couriers' averages.
-- ---------------------------------------------------------------------------
SELECT e.employee_id                 AS courier_id,
       e.full_name                   AS courier_name,
       b.code                        AS branch_code,
       count(*)                      AS reviews,
       round(avg(r.rating), 2)       AS avg_rating
  FROM review r
  JOIN customer_order o ON o.order_id    = r.order_id
  JOIN employee e       ON e.employee_id = o.courier_id
  JOIN branch b         ON b.branch_id   = e.branch_id
 GROUP BY e.employee_id, e.full_name, b.code
HAVING avg(r.rating) > (SELECT avg(rating) FROM review)
 ORDER BY avg_rating DESC, courier_id;

-- ---------------------------------------------------------------------------
-- Q7. Ingredients that have stock on hand in a branch but no usage there in
--     the last 90 days of the data (dead stock that may spoil).
--     Expected rows: 4 (LAMB-CUBE in every branch: Kuzu Şiş left the menu on
--     15 September 2026).
--
--     "The last 90 days of the data" ends at the newest stock movement, not
--     at now(), so the answer does not change with the day the query runs.
--     Usage = ORDER_USAGE or PREP_OUT: an ingredient that only goes into prep
--     batches (e.g. BEEF-MINCE into KOFTE-MIX) is in use, not dead. Counting
--     ORDER_USAGE alone would return 36 rows, most of them such components.
-- ---------------------------------------------------------------------------
WITH data_end AS (
  SELECT max(moved_at) AS t FROM stock_movement
)
SELECT b.code AS branch_code,
       i.code AS ingredient_code,
       i.name AS ingredient_name,
       s.on_hand,
       i.unit,
       (SELECT max(m.moved_at)
          FROM stock_movement m
         WHERE m.branch_id = s.branch_id
           AND m.ingredient_id = s.ingredient_id
           AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')) AS last_used_at
  FROM branch_stock s
  JOIN branch b     ON b.branch_id     = s.branch_id
  JOIN ingredient i ON i.ingredient_id = s.ingredient_id
 CROSS JOIN data_end d
 WHERE s.on_hand > 0
   AND NOT EXISTS (SELECT 1
                     FROM stock_movement m
                    WHERE m.branch_id     = s.branch_id
                      AND m.ingredient_id = s.ingredient_id
                      AND m.kind IN ('ORDER_USAGE', 'PREP_OUT')
                      AND m.moved_at > d.t - interval '90 days')
 ORDER BY b.code, i.code;

-- ---------------------------------------------------------------------------
-- Q8. Orders whose stored total differs from the total recomputed from their
--     lines, discount, delivery fee and VAT (consistency check).
--     Expected rows: 0.
--
--     total is a generated column over subtotal, discount and delivery_fee,
--     so it cannot drift from them. What can drift is subtotal: it is kept by
--     a trigger, not computed. This query therefore recomputes from the lines
--     themselves. An order without lines (an empty CART) has a lines sum of 0.
-- ---------------------------------------------------------------------------
SELECT o.order_id,
       o.status,
       o.total                                                          AS stored_total,
       round((coalesce(l.lines_sum, 0) - o.discount + o.delivery_fee) * 1.20, 2) AS recomputed_total
  FROM customer_order o
  LEFT JOIN (SELECT order_id, sum(quantity * unit_price) AS lines_sum
               FROM order_line
              GROUP BY order_id) l ON l.order_id = o.order_id
 WHERE o.total <> round((coalesce(l.lines_sum, 0) - o.discount + o.delivery_fee) * 1.20, 2)
 ORDER BY o.order_id;

-- ---------------------------------------------------------------------------
-- Q9. For all PLANNED prep batches together: required quantity per ingredient
--     and branch vs. available stock, showing only shortages.
--     Expected rows: 1.
--
--     A batch of N needs quantity_per_batch x N of every prep-recipe component
--     (BR7). The needs of all planned batches of a branch are added up first,
--     because two batches can draw on the same component (e.g. ADANA-MIX and
--     LAHMACUN-MIX both use CHILI-FLAKES). A missing stock row counts as 0.
-- ---------------------------------------------------------------------------
WITH need AS (
  SELECT pb.branch_id,
         r.component_id                     AS ingredient_id,
         sum(pb.batches * r.quantity_per_batch) AS required
    FROM prep_batch pb
    JOIN prep_recipe_line r ON r.prepared_id = pb.ingredient_id
   WHERE pb.status = 'PLANNED'
   GROUP BY pb.branch_id, r.component_id
)
SELECT b.code                                   AS branch_code,
       i.code                                   AS ingredient_code,
       i.unit,
       n.required,
       coalesce(s.on_hand - s.reserved, 0)      AS available,
       n.required - coalesce(s.on_hand - s.reserved, 0) AS shortage
  FROM need n
  JOIN branch b     ON b.branch_id     = n.branch_id
  JOIN ingredient i ON i.ingredient_id = n.ingredient_id
  LEFT JOIN branch_stock s ON s.branch_id = n.branch_id AND s.ingredient_id = n.ingredient_id
 WHERE n.required > coalesce(s.on_hand - s.reserved, 0)
 ORDER BY shortage DESC, b.code, i.code;

-- ---------------------------------------------------------------------------
-- Q10. For each ingredient, the cheapest supplier and the price difference to
--      the preferred supplier.
--      Expected rows: 58 (the ingredients that have supplier offers; the five
--      prepared ingredients that are only made in the kitchen have none).
--      On the sample data the preferred offer is the cheapest one for 56 of
--      them, so only FLOUR and YOGHURT show a difference above 0.
--
--      DISTINCT ON keeps the first row per ingredient in the ORDER BY order,
--      i.e. the lowest price. Unlike RANK in Q5 it always returns one row per
--      ingredient, so ties need a tie-breaker to stay deterministic: shorter
--      lead time first, then supplier id.
-- ---------------------------------------------------------------------------
WITH cheapest AS (
  SELECT DISTINCT ON (o.ingredient_id)
         o.ingredient_id, o.supplier_id, o.price, o.lead_time_days
    FROM supplier_offer o
   ORDER BY o.ingredient_id, o.price, o.lead_time_days, o.supplier_id
)
SELECT i.code                       AS ingredient_code,
       i.name                       AS ingredient_name,
       cs.name                      AS cheapest_supplier,
       c.price                      AS cheapest_price,
       ps.name                      AS preferred_supplier,
       p.price                      AS preferred_price,
       p.price - c.price            AS price_difference,
       round(100 * (p.price - c.price) / c.price, 1) AS difference_pct
  FROM cheapest c
  JOIN ingredient i  ON i.ingredient_id = c.ingredient_id
  JOIN supplier cs   ON cs.supplier_id  = c.supplier_id
  LEFT JOIN supplier_offer p ON p.ingredient_id = c.ingredient_id AND p.is_preferred
  LEFT JOIN supplier ps      ON ps.supplier_id  = p.supplier_id
 ORDER BY price_difference DESC NULLS LAST, i.code;

-- ---------------------------------------------------------------------------
-- Q11. Employees with their manager's name and their branch's headcount
--      (self-join).
--      Expected rows: 42 (every employee).
--
--      employee is joined to itself: m is the same table in the role of the
--      manager. LEFT JOIN keeps the four branch managers, whose manager_id is
--      NULL; an inner join would drop them and return 38 rows. The headcount
--      is a window count over the branch, so the rows are not collapsed.
-- ---------------------------------------------------------------------------
SELECT b.code                                        AS branch_code,
       e.employee_id,
       e.full_name,
       e.kind,
       m.full_name                                   AS manager_name,
       count(*) OVER (PARTITION BY e.branch_id)      AS branch_headcount
  FROM employee e
  JOIN branch b        ON b.branch_id   = e.branch_id
  LEFT JOIN employee m ON m.employee_id = e.manager_id
 ORDER BY b.code, e.kind, e.full_name;

-- ---------------------------------------------------------------------------
-- Q12. Campaigns that have used more than 80 % of their maximum number of
--      uses, with the number of uses left.
--      Expected rows: 2 (SEVGILI15 and YILSONU20, both used up).
--
--      A use is an order with the campaign that is not in CART and not
--      CANCELLED (assumption 8): a cancelled order gives its use back.
-- ---------------------------------------------------------------------------
WITH uses AS (
  SELECT campaign_id, count(*) AS used
    FROM customer_order
   WHERE campaign_id IS NOT NULL
     AND status NOT IN ('CART', 'CANCELLED')
   GROUP BY campaign_id
)
SELECT c.code,
       c.kind,
       (c.valid_from AT TIME ZONE 'Europe/Istanbul')::date AS valid_from,
       (c.valid_to   AT TIME ZONE 'Europe/Istanbul')::date AS valid_to,
       c.max_uses,
       coalesce(u.used, 0)                                 AS used,
       c.max_uses - coalesce(u.used, 0)                    AS uses_left,
       round(100.0 * coalesce(u.used, 0) / c.max_uses, 1)  AS used_pct
  FROM campaign c
  LEFT JOIN uses u ON u.campaign_id = c.campaign_id
 WHERE coalesce(u.used, 0) > 0.8 * c.max_uses
 ORDER BY used_pct DESC, c.code;
