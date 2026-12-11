-- Part I: roles, demo login users, grants (least privilege).
--
-- Seven NOLOGIN group roles, one per actor, and two demo login users for the
-- clerk-like roles. Each role gets only what its tasks in docs/requirements.md
-- need. The privilege matrix in docs/security.md is the same list as a table.
--
-- Principles:
--   * PUBLIC gets nothing: no schema usage, no EXECUTE on routines.
--   * Balance tables (branch_stock: on_hand and reserved) and order statuses
--     are never written by a clerk role directly. They change only inside the
--     SECURITY DEFINER procedures, so every change passes the procedures' checks.
--   * Column privileges: a role reads or writes only the columns it needs
--     (BR12: phone and e-mail of customers; BR4: an order clerk cannot set a
--     line's unit_price, the trigger fills it from the menu).
--   * Views run with their owner's privileges, so a role that may read a view
--     needs no privilege on the tables below it.
--   * The procedures belong to food_admin, not to the build role. A SECURITY
--     DEFINER routine runs with its owner's rights; if the owner were a
--     superuser, a mistake in a procedure would have superuser power.

SET search_path = food;

-- ---------------------------------------------------------------------------
-- Roles
-- ---------------------------------------------------------------------------
CREATE ROLE food_admin         NOLOGIN;
CREATE ROLE order_clerk        NOLOGIN;
CREATE ROLE kitchen_clerk      NOLOGIN;
CREATE ROLE dispatcher         NOLOGIN;
CREATE ROLE purchasing_officer NOLOGIN;
CREATE ROLE support_agent      NOLOGIN;
CREATE ROLE auditor            NOLOGIN;

-- Demo login users. No password is set here: give one with \password if the
-- server's pg_hba.conf asks for it. INHERIT (the default) means they use the
-- group role's privileges without SET ROLE.
CREATE ROLE demo_order_clerk   LOGIN IN ROLE order_clerk;
CREATE ROLE demo_kitchen_clerk LOGIN IN ROLE kitchen_clerk;

-- The administrator manages membership of the project roles (requirements:
-- "Manage roles and users"), without the cluster-wide CREATEROLE.
GRANT order_clerk, kitchen_clerk, dispatcher, purchasing_officer, support_agent, auditor
   TO food_admin WITH ADMIN OPTION;

-- ---------------------------------------------------------------------------
-- Nothing for PUBLIC
-- ---------------------------------------------------------------------------
REVOKE ALL ON SCHEMA food FROM PUBLIC;
REVOKE ALL ON ALL TABLES    IN SCHEMA food FROM PUBLIC;
-- Functions and procedures get EXECUTE for PUBLIC by default; take it back.
REVOKE EXECUTE ON ALL FUNCTIONS  IN SCHEMA food FROM PUBLIC;
REVOKE EXECUTE ON ALL PROCEDURES IN SCHEMA food FROM PUBLIC;

GRANT USAGE ON SCHEMA food
   TO food_admin, order_clerk, kitchen_clerk, dispatcher, purchasing_officer, support_agent, auditor;

-- ---------------------------------------------------------------------------
-- Procedure owner
-- ---------------------------------------------------------------------------
-- ALTER ... OWNER needs the build role to be able to act as food_admin. A
-- superuser can already; a CREATEROLE build role gets the membership here.
GRANT food_admin TO CURRENT_USER;

ALTER PROCEDURE place_order(integer)                                          OWNER TO food_admin;
ALTER PROCEDURE dispatch_order(integer, integer)                              OWNER TO food_admin;
ALTER PROCEDURE receive_purchase_order_line(integer, quantity)                OWNER TO food_admin;
ALTER PROCEDURE complete_prep_batch(integer)                                  OWNER TO food_admin;
ALTER PROCEDURE cancel_order(integer)                                         OWNER TO food_admin;
ALTER PROCEDURE start_preparing(integer)                                      OWNER TO food_admin;
ALTER PROCEDURE deliver_order(integer)                                        OWNER TO food_admin;
ALTER PROCEDURE record_stock_change(integer, integer, movement_kind, quantity, text) OWNER TO food_admin;
-- Trigger functions that write or lock rows the acting role may not touch.
ALTER FUNCTION trg_order_line_subtotal()   OWNER TO food_admin;
ALTER FUNCTION trg_payment_within_total()  OWNER TO food_admin;
ALTER FUNCTION trg_refund_within_payment() OWNER TO food_admin;

-- ---------------------------------------------------------------------------
-- food_admin: master data and everything else, except rewriting history
-- ---------------------------------------------------------------------------
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA food TO food_admin;
-- The audit log and the stock ledger are append-only for everyone, the
-- administrator included: whoever is audited must not be able to edit the log.
REVOKE UPDATE, DELETE ON audit_log, stock_movement FROM food_admin;
GRANT EXECUTE ON ALL FUNCTIONS  IN SCHEMA food TO food_admin;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA food TO food_admin;

-- ---------------------------------------------------------------------------
-- auditor: reads everything, changes nothing
-- ---------------------------------------------------------------------------
GRANT SELECT ON ALL TABLES IN SCHEMA food TO auditor;       -- tables and views, audit_log included
GRANT EXECUTE ON FUNCTION portions_available(integer, integer), order_requirements(integer), order_total(integer)
   TO auditor;                                              -- read-only (STABLE) functions only

-- ---------------------------------------------------------------------------
-- Reference data most actors read
-- ---------------------------------------------------------------------------
GRANT SELECT ON branch, category, menu_item, ingredient
   TO order_clerk, kitchen_clerk, dispatcher, purchasing_officer, support_agent;
GRANT EXECUTE ON FUNCTION portions_available(integer, integer), order_requirements(integer), order_total(integer)
   TO order_clerk, kitchen_clerk, support_agent;
-- A view reads its tables with its owner's privileges, but a function called
-- inside the view runs with the CALLER's privileges (functions are SECURITY
-- INVOKER by default). v_menu_availability calls portions_available, which
-- reads recipe_line and branch_stock, so its readers need SELECT on both.
-- Reading is harmless; writing branch_stock stays with the procedures.
GRANT SELECT ON recipe_line, branch_stock TO order_clerk, kitchen_clerk;

-- ---------------------------------------------------------------------------
-- order_clerk (call centre and website)
-- ---------------------------------------------------------------------------
GRANT SELECT ON delivery_zone, campaign, v_menu_availability, v_customer_directory TO order_clerk;
-- Customers: register new ones; read everything except phone and e-mail (BR12).
GRANT SELECT (customer_id, full_name, created_at, wallet_balance) ON customer TO order_clerk;
GRANT INSERT (full_name, phone, email)                            ON customer TO order_clerk;
GRANT SELECT, INSERT, UPDATE ON customer_address TO order_clerk;
-- Orders: create a CART order and edit its lines. No UPDATE on customer_order:
-- placing and cancelling go through place_order and cancel_order.
GRANT SELECT ON customer_order TO order_clerk;
GRANT INSERT (customer_id, address_no, branch_id, campaign_id) ON customer_order TO order_clerk;
GRANT DELETE ON customer_order TO order_clerk;               -- only CART orders, by trigger (BR10)
GRANT SELECT ON order_line TO order_clerk;
GRANT INSERT (order_id, line_no, menu_item_id, quantity) ON order_line TO order_clerk;   -- no unit_price (BR4)
GRANT UPDATE (quantity) ON order_line TO order_clerk;
GRANT DELETE ON order_line TO order_clerk;
-- Payments and wallet top-ups (BR9 is checked by triggers).
GRANT SELECT, INSERT ON payment, wallet_transaction TO order_clerk;
GRANT UPDATE (wallet_balance) ON customer TO order_clerk;
GRANT EXECUTE ON PROCEDURE place_order(integer), cancel_order(integer) TO order_clerk;

-- ---------------------------------------------------------------------------
-- kitchen_clerk
-- ---------------------------------------------------------------------------
GRANT SELECT ON v_open_orders, v_stock_status, v_menu_availability, prep_recipe_line,
                prep_batch, order_line
   TO kitchen_clerk;
-- Plans and edits PLANNED batches through the plan board; the check option
-- keeps a batch from being completed or cancelled there.
GRANT SELECT, INSERT, UPDATE ON v_planned_prep_batches TO kitchen_clerk;
GRANT EXECUTE ON PROCEDURE start_preparing(integer), complete_prep_batch(integer),
                           record_stock_change(integer, integer, movement_kind, quantity, text)
   TO kitchen_clerk;

-- ---------------------------------------------------------------------------
-- dispatcher
-- ---------------------------------------------------------------------------
GRANT SELECT ON v_open_orders, courier, customer_order, delivery_zone TO dispatcher;
GRANT SELECT (employee_id, branch_id, kind, full_name) ON employee TO dispatcher;   -- no wage, no phone
GRANT SELECT, INSERT ON courier_shift TO dispatcher;
GRANT UPDATE (ends_at) ON courier_shift TO dispatcher;                              -- close a shift
GRANT EXECUTE ON PROCEDURE dispatch_order(integer, integer), deliver_order(integer) TO dispatcher;

-- ---------------------------------------------------------------------------
-- purchasing_officer
-- ---------------------------------------------------------------------------
GRANT SELECT, INSERT, UPDATE ON supplier, supplier_offer TO purchasing_officer;
GRANT DELETE ON supplier_offer TO purchasing_officer;
GRANT SELECT ON branch_stock, v_stock_status, purchase_order, po_line TO purchasing_officer;
GRANT INSERT (supplier_id, branch_id, ordered_at) ON purchase_order TO purchasing_officer;
-- Lines are ordered here, but received only by the procedure (BR8).
GRANT INSERT (po_id, line_no, ingredient_id, ordered_qty, unit_price) ON po_line TO purchasing_officer;
GRANT EXECUTE ON PROCEDURE receive_purchase_order_line(integer, quantity) TO purchasing_officer;

-- ---------------------------------------------------------------------------
-- support_agent: the only actor besides food_admin who reads phone and e-mail
-- ---------------------------------------------------------------------------
GRANT SELECT ON customer, customer_address, customer_order, order_line, payment, refund,
                wallet_transaction, review, v_customer_directory
   TO support_agent;
GRANT INSERT ON refund, wallet_transaction TO support_agent;        -- BR9 checked by trigger
GRANT UPDATE (wallet_balance) ON customer TO support_agent;         -- refund to the wallet
