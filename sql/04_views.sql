-- Part F: the five required views and an updatable view WITH CHECK OPTION.
--   v_stock_status          stock per ingredient and branch
--   v_open_orders           placed but not yet delivered, with their age
--   v_monthly_sales         delivered sales per branch and month
--   v_menu_availability     portions each branch can still cook
--   v_customer_directory    customers without the confidential columns (BR12)
--   v_planned_prep_batches  updatable, WITH CHECK OPTION
-- The demonstration of a rejected update is in sql/20_tests.sql (it needs data,
-- and this file runs before the seed).

SET search_path = food;

-- ---------------------------------------------------------------------------
-- v_stock_status: on hand, reserved, available, below-reorder flag
-- ---------------------------------------------------------------------------
-- available = on_hand - reserved: what a new order can still reserve (BR2).
-- The reorder check uses available stock, not on hand, because reserved
-- stock is already promised to placed orders.
CREATE VIEW v_stock_status AS
SELECT b.branch_id,
       b.code                       AS branch_code,
       i.ingredient_id,
       i.code                       AS ingredient_code,
       i.name                       AS ingredient_name,
       i.unit,
       s.on_hand,
       s.reserved,
       s.on_hand - s.reserved       AS available,
       s.reorder_level,
       (s.on_hand - s.reserved) < s.reorder_level AS below_reorder
  FROM branch_stock s
  JOIN branch     b ON b.branch_id     = s.branch_id
  JOIN ingredient i ON i.ingredient_id = s.ingredient_id;

-- ---------------------------------------------------------------------------
-- v_open_orders: placed but not yet delivered, with their age in minutes
-- ---------------------------------------------------------------------------
-- The age is measured against now(). A session can fix the clock with
--   SET food.as_of = '2026-12-31 22:30+03';
-- so that demos and tests on the 2026 sample data give stable, positive ages.
-- nullif(..., '') is needed because after RESET the setting is an empty
-- string, not NULL, and ''::timestamptz would fail.
CREATE VIEW v_open_orders AS
SELECT o.order_id,
       b.code                       AS branch_code,
       o.customer_id,
       c.full_name                  AS customer_name,
       o.status,
       o.placed_at,
       o.promised_at,
       o.courier_id,
       o.dispatched_at,
       o.total,
       floor(extract(epoch FROM clock.ref - o.placed_at) / 60)::integer AS age_minutes,
       clock.ref > o.promised_at    AS past_promised_time
  FROM customer_order o
  JOIN branch   b ON b.branch_id   = o.branch_id
  JOIN customer c ON c.customer_id = o.customer_id
 CROSS JOIN (SELECT coalesce(nullif(current_setting('food.as_of', true), '')::timestamptz,
                             now()) AS ref) AS clock
 WHERE o.status IN ('PLACED', 'PREPARING', 'ON_THE_WAY');

-- ---------------------------------------------------------------------------
-- v_monthly_sales: delivered orders per branch and month
-- ---------------------------------------------------------------------------
-- Only DELIVERED orders are sales: cancelled orders never were, open orders
-- not yet. The month is taken in Europe/Istanbul time explicitly, so the
-- result does not depend on the client's TimeZone setting (assumption 19).
-- net_sales = lines - campaign discount, without VAT and delivery fee.
-- Refunds are not subtracted: they are VAT-inclusive and can fall in a later
-- month than the order.
CREATE VIEW v_monthly_sales AS
SELECT b.branch_id,
       b.code                                                    AS branch_code,
       date_trunc('month', o.placed_at AT TIME ZONE 'Europe/Istanbul')::date AS month,
       count(*)                                                  AS delivered_orders,
       sum(o.subtotal)                                           AS gross_sales,
       sum(o.discount)                                           AS discounts,
       sum(o.subtotal - o.discount)                              AS net_sales,
       sum(o.delivery_fee)                                       AS delivery_fees,
       sum(o.total)                                              AS total_with_vat,
       round(avg(o.subtotal - o.discount), 2)                    AS avg_basket
  FROM customer_order o
  JOIN branch b ON b.branch_id = o.branch_id
 WHERE o.status = 'DELIVERED'
 GROUP BY b.branch_id, b.code, date_trunc('month', o.placed_at AT TIME ZONE 'Europe/Istanbul');

-- ---------------------------------------------------------------------------
-- v_menu_availability: per branch and active menu item, portions still possible
-- ---------------------------------------------------------------------------
-- Every branch serves the whole active menu, so the rows are branch x active
-- menu item. The order clerk checks this before placing an order.
CREATE VIEW v_menu_availability AS
SELECT b.branch_id,
       b.code               AS branch_code,
       m.menu_item_id,
       m.code               AS menu_item_code,
       m.name               AS menu_item_name,
       m.menu_price,
       portions_available(m.menu_item_id, b.branch_id) AS portions_available
  FROM branch b
 CROSS JOIN menu_item m
 WHERE m.is_active;

-- ---------------------------------------------------------------------------
-- v_customer_directory: customer data without e-mail, phone masked (BR12)
-- ---------------------------------------------------------------------------
-- A view runs with the privileges of its owner, so a role that may not read
-- customer.phone can still read this view. That works only while the view is
-- NOT created WITH (security_invoker = true). The grants are in 05_security.sql.
CREATE VIEW v_customer_directory AS
SELECT c.customer_id,
       c.full_name,
       '******' || right(regexp_replace(c.phone, '\D', '', 'g'), 4) AS phone_masked,
       c.created_at,
       c.wallet_balance
  FROM customer c;

-- ---------------------------------------------------------------------------
-- v_planned_prep_batches: the kitchen's plan board (updatable)
-- ---------------------------------------------------------------------------
-- One table, no joins, aggregates or DISTINCT, so PostgreSQL can update it
-- automatically. Through this view a kitchen clerk plans batches and edits
-- planned ones. WITH CHECK OPTION rejects any insert or update whose row would
-- leave the view: a batch is completed only by complete_prep_batch (BR7),
-- never by editing its status here.
-- CASCADED (the default) would also check the conditions of any view below
-- this one; there is none, so LOCAL and CASCADED behave the same here.
CREATE VIEW v_planned_prep_batches AS
SELECT batch_id,
       branch_id,
       ingredient_id,
       batches,
       status,
       planned_at
  FROM prep_batch
 WHERE status = 'PLANNED'
WITH CASCADED CHECK OPTION;
