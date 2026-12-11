-- Part C: tables, keys and constraints for S3 Food Ordering (Lezzet Durağı).
-- All objects live in schema food, not public.
--
-- Conventions
--   * Surrogate keys: integer identity columns named <table>_id.
--     Natural keys (codes, names, phone, e-mail) are declared UNIQUE.
--   * Weak entities (address, order line, PO line, delivery zone) have a composite
--     primary key = owner key + partial key, and ON DELETE CASCADE from the owner.
--   * Every other foreign key is ON DELETE RESTRICT: a row that business
--     documents refer to cannot be deleted (BR10). RESTRICT is written out even
--     where it equals the default, so that every choice is visible.
--   * Amounts are TRY with 2 decimals; quantities are in the ingredient's unit
--     with 3 decimals.

CREATE SCHEMA food;

SET search_path = food;

-- ---------------------------------------------------------------------------
-- Domains and enum types
-- ---------------------------------------------------------------------------
CREATE DOMAIN amount_try AS numeric(10,2) CHECK (VALUE >= 0);
CREATE DOMAIN quantity   AS numeric(12,3);

CREATE TYPE unit_kind       AS ENUM ('kg', 'l', 'pcs');
CREATE TYPE employee_kind   AS ENUM ('MANAGER', 'COOK', 'COURIER', 'CASHIER');
CREATE TYPE order_status    AS ENUM ('CART', 'PLACED', 'PREPARING', 'ON_THE_WAY', 'DELIVERED', 'CANCELLED');
CREATE TYPE payment_method  AS ENUM ('CARD', 'CASH', 'WALLET');
CREATE TYPE wallet_txn_kind AS ENUM ('TOP_UP', 'PAYMENT', 'REFUND', 'ADJUSTMENT');
CREATE TYPE campaign_kind   AS ENUM ('PERCENT', 'FREE_DELIVERY');
CREATE TYPE po_status       AS ENUM ('ORDERED', 'PARTIALLY_RECEIVED', 'RECEIVED', 'CANCELLED');
CREATE TYPE prep_status     AS ENUM ('PLANNED', 'COMPLETED', 'CANCELLED');
CREATE TYPE movement_kind   AS ENUM ('RECEIPT', 'ORDER_USAGE', 'PREP_IN', 'PREP_OUT', 'WASTE', 'ADJUSTMENT');

-- ---------------------------------------------------------------------------
-- Branches and delivery zones
-- ---------------------------------------------------------------------------
CREATE TABLE branch (
  branch_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code      text NOT NULL UNIQUE CHECK (code ~ '^[A-Z]{3}$'),
  name      text NOT NULL UNIQUE,
  city      text NOT NULL,
  district  text NOT NULL,
  address   text NOT NULL,
  phone     text NOT NULL
);

-- Weak entity of branch: the CURRENT delivery fee to a district.
-- The fee actually charged is copied into customer_order (BR4).
CREATE TABLE delivery_zone (
  branch_id    integer    NOT NULL REFERENCES branch ON DELETE CASCADE,
  district     text       NOT NULL,
  delivery_fee amount_try NOT NULL,
  PRIMARY KEY (branch_id, district)
);

-- ---------------------------------------------------------------------------
-- Employees: supertype employee, subtypes courier and cook
-- ---------------------------------------------------------------------------
CREATE TABLE employee (
  employee_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  branch_id    integer       NOT NULL REFERENCES branch ON DELETE RESTRICT,
  manager_id   integer       REFERENCES employee ON DELETE RESTRICT,  -- recursive; NULL for branch managers
  kind         employee_kind NOT NULL,
  full_name    text          NOT NULL,
  phone        text          NOT NULL UNIQUE,
  hire_date    date          NOT NULL,
  monthly_wage amount_try    NOT NULL CHECK (monthly_wage > 0),
  CONSTRAINT employee_not_own_manager CHECK (manager_id IS DISTINCT FROM employee_id),
  UNIQUE (employee_id, kind)          -- target of the subtypes' composite FKs
);

-- Disjoint specialization: each subtype row repeats the kind, fixed by a CHECK,
-- and references (employee_id, kind). An employee whose kind is COOK can
-- therefore never get a courier row, and vice versa.
CREATE TABLE courier (
  employee_id   integer       PRIMARY KEY,
  kind          employee_kind NOT NULL DEFAULT 'COURIER' CHECK (kind = 'COURIER'),
  vehicle_type  text          NOT NULL CHECK (vehicle_type IN ('MOTORBIKE', 'SCOOTER', 'BICYCLE')),
  licence_plate text          UNIQUE,
  CONSTRAINT courier_plate_iff_motor CHECK ((vehicle_type = 'BICYCLE') = (licence_plate IS NULL)),
  FOREIGN KEY (employee_id, kind) REFERENCES employee (employee_id, kind) ON DELETE CASCADE
);

CREATE TABLE cook (
  employee_id     integer       PRIMARY KEY,
  kind            employee_kind NOT NULL DEFAULT 'COOK' CHECK (kind = 'COOK'),
  kitchen_station text          NOT NULL CHECK (kitchen_station IN ('GRILL', 'PIDE_OVEN', 'SOUP', 'COLD', 'DESSERT')),
  FOREIGN KEY (employee_id, kind) REFERENCES employee (employee_id, kind) ON DELETE CASCADE
);

-- A shift belongs to a courier; its branch is the courier's branch (no branch column).
CREATE TABLE courier_shift (
  shift_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  courier_id integer     NOT NULL REFERENCES courier ON DELETE RESTRICT,
  starts_at  timestamptz NOT NULL,
  ends_at    timestamptz,                         -- NULL while the shift is open
  CONSTRAINT courier_shift_ends_after_start CHECK (ends_at > starts_at),
  UNIQUE (courier_id, starts_at)
);

-- ---------------------------------------------------------------------------
-- Customers, addresses and wallets
-- ---------------------------------------------------------------------------
CREATE TABLE customer (
  customer_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  full_name      text        NOT NULL,
  phone          text        NOT NULL UNIQUE,     -- confidential (BR12)
  email          text        NOT NULL CHECK (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),  -- confidential (BR12)
  created_at     timestamptz NOT NULL DEFAULT now(),
  wallet_balance amount_try  NOT NULL DEFAULT 0  -- never negative; = sum of wallet_transaction.amount
);
-- E-mail addresses are unique regardless of letter case (expression index).
CREATE UNIQUE INDEX customer_email_lower_key ON customer (lower(email));

-- Weak entity of customer.
CREATE TABLE customer_address (
  customer_id integer  NOT NULL REFERENCES customer ON DELETE CASCADE,
  address_no  smallint NOT NULL CHECK (address_no > 0),
  label       text     NOT NULL DEFAULT 'Home',
  city        text     NOT NULL,
  district    text     NOT NULL,
  street      text     NOT NULL,
  PRIMARY KEY (customer_id, address_no),
  UNIQUE (customer_id, label)
);

-- ---------------------------------------------------------------------------
-- Menu, ingredients and recipes
-- ---------------------------------------------------------------------------
CREATE TABLE category (
  category_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name        text NOT NULL UNIQUE
);

CREATE TABLE menu_item (
  menu_item_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code         text       NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9-]{2,12}$'),
  name         text       NOT NULL UNIQUE,
  category_id  integer    NOT NULL REFERENCES category ON DELETE RESTRICT,
  menu_price   amount_try NOT NULL CHECK (menu_price > 0),   -- current price; old orders keep theirs (BR4)
  is_active    boolean    NOT NULL DEFAULT true
);

-- batch_yield is set only for ingredients that the kitchen can prepare in batches.
CREATE TABLE ingredient (
  ingredient_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code          text      NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9-]{2,20}$'),
  name          text      NOT NULL UNIQUE,
  unit          unit_kind NOT NULL,
  batch_yield   quantity  CHECK (batch_yield > 0)
);

-- M:N menu item - ingredient: how much of the ingredient one portion needs.
CREATE TABLE recipe_line (
  menu_item_id         integer  NOT NULL REFERENCES menu_item  ON DELETE CASCADE,
  ingredient_id        integer  NOT NULL REFERENCES ingredient ON DELETE RESTRICT,
  quantity_per_portion quantity NOT NULL CHECK (quantity_per_portion > 0),
  PRIMARY KEY (menu_item_id, ingredient_id)
);

-- Recursive M:N on ingredient: what one batch of a prepared ingredient needs.
CREATE TABLE prep_recipe_line (
  prepared_id        integer  NOT NULL REFERENCES ingredient ON DELETE CASCADE,
  component_id       integer  NOT NULL REFERENCES ingredient ON DELETE RESTRICT,
  quantity_per_batch quantity NOT NULL CHECK (quantity_per_batch > 0),
  PRIMARY KEY (prepared_id, component_id),
  CHECK (prepared_id <> component_id)
);

-- ---------------------------------------------------------------------------
-- Suppliers and purchasing
-- ---------------------------------------------------------------------------
CREATE TABLE supplier (
  supplier_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name        text NOT NULL UNIQUE,
  city        text NOT NULL,
  phone       text NOT NULL,
  email       text NOT NULL
);

-- M:N supplier - ingredient.
CREATE TABLE supplier_offer (
  supplier_id    integer    NOT NULL REFERENCES supplier   ON DELETE RESTRICT,
  ingredient_id  integer    NOT NULL REFERENCES ingredient ON DELETE RESTRICT,
  price          amount_try NOT NULL CHECK (price > 0),
  lead_time_days smallint   NOT NULL CHECK (lead_time_days BETWEEN 0 AND 60),
  is_preferred   boolean    NOT NULL DEFAULT false,
  PRIMARY KEY (supplier_id, ingredient_id)
);
-- At most one preferred offer per ingredient (partial unique index).
CREATE UNIQUE INDEX supplier_offer_one_preferred ON supplier_offer (ingredient_id) WHERE is_preferred;

CREATE TABLE purchase_order (
  po_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  supplier_id integer     NOT NULL REFERENCES supplier ON DELETE RESTRICT,
  branch_id   integer     NOT NULL REFERENCES branch   ON DELETE RESTRICT,
  ordered_at  timestamptz NOT NULL,
  status      po_status   NOT NULL DEFAULT 'ORDERED'
);

-- Weak entity of purchase_order. received_qty is the sum of its receipts (BR8).
-- The natural key is (po_id, line_no). po_line_id is a surrogate key next to
-- it, because the required procedure receive_purchase_order_line(po_line_id,
-- quantity) names a line with one value. Foreign keys keep using the natural key.
CREATE TABLE po_line (
  po_line_id    integer GENERATED ALWAYS AS IDENTITY UNIQUE,
  po_id         integer    NOT NULL REFERENCES purchase_order ON DELETE CASCADE,
  line_no       smallint   NOT NULL CHECK (line_no > 0),
  ingredient_id integer    NOT NULL REFERENCES ingredient ON DELETE RESTRICT,
  ordered_qty   quantity   NOT NULL CHECK (ordered_qty > 0),
  unit_price    amount_try NOT NULL CHECK (unit_price > 0),
  received_qty  quantity   NOT NULL DEFAULT 0,
  CONSTRAINT po_line_received_within_ordered CHECK (received_qty BETWEEN 0 AND ordered_qty),  -- BR8
  PRIMARY KEY (po_id, line_no),
  UNIQUE (po_id, ingredient_id)
);

-- ---------------------------------------------------------------------------
-- Current stock, prep batches and the stock ledger
-- ---------------------------------------------------------------------------
-- M:N branch - ingredient. on_hand = sum of stock_movement.quantity (BR6),
-- maintained by the stock trigger; never negative (BR1).
CREATE TABLE branch_stock (
  branch_id     integer  NOT NULL REFERENCES branch     ON DELETE RESTRICT,
  ingredient_id integer  NOT NULL REFERENCES ingredient ON DELETE RESTRICT,
  on_hand       quantity NOT NULL DEFAULT 0 CONSTRAINT branch_stock_on_hand_not_negative CHECK (on_hand >= 0),  -- BR1
  reserved      quantity NOT NULL DEFAULT 0 CONSTRAINT branch_stock_reserved_not_negative CHECK (reserved >= 0),
  reorder_level quantity NOT NULL DEFAULT 0 CHECK (reorder_level >= 0),
  -- Together with reserved >= 0 this also implies on_hand >= 0; BR1 keeps its own
  -- named check so that a violation reports the rule it breaks.
  CONSTRAINT branch_stock_reserved_within_on_hand CHECK (reserved <= on_hand),
  PRIMARY KEY (branch_id, ingredient_id)
);

CREATE TABLE prep_batch (
  batch_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  branch_id     integer     NOT NULL REFERENCES branch     ON DELETE RESTRICT,
  ingredient_id integer     NOT NULL REFERENCES ingredient ON DELETE RESTRICT,  -- the prepared ingredient
  batches       integer     NOT NULL CHECK (batches > 0),
  status        prep_status NOT NULL DEFAULT 'PLANNED',
  planned_at    timestamptz NOT NULL,
  completed_at  timestamptz,
  CONSTRAINT prep_batch_completed_at_iff_completed CHECK ((status = 'COMPLETED') = (completed_at IS NOT NULL)),
  CONSTRAINT prep_batch_completed_after_planned  CHECK (completed_at >= planned_at)
);

-- ---------------------------------------------------------------------------
-- Campaigns, orders, lines, payments, refunds, reviews
-- ---------------------------------------------------------------------------
CREATE TABLE campaign (
  campaign_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code         text          NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9]{3,20}$'),
  kind         campaign_kind NOT NULL,
  percent_off  numeric(5,2)  CHECK (percent_off > 0 AND percent_off <= 100),
  min_subtotal amount_try    NOT NULL DEFAULT 0,
  valid_from   timestamptz   NOT NULL,
  valid_to     timestamptz   NOT NULL,
  max_uses     integer       NOT NULL CHECK (max_uses > 0),
  CONSTRAINT campaign_valid_period         CHECK (valid_to > valid_from),
  CONSTRAINT campaign_percent_iff_percent  CHECK ((kind = 'PERCENT') = (percent_off IS NOT NULL))
);

CREATE TABLE customer_order (
  order_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id   integer      NOT NULL,
  address_no    smallint     NOT NULL,
  branch_id     integer      NOT NULL REFERENCES branch   ON DELETE RESTRICT,
  campaign_id   integer               REFERENCES campaign ON DELETE RESTRICT,
  courier_id    integer               REFERENCES courier  ON DELETE RESTRICT,
  status        order_status NOT NULL DEFAULT 'CART',
  created_at    timestamptz  NOT NULL DEFAULT now(),
  placed_at     timestamptz,
  promised_at   timestamptz,
  dispatched_at timestamptz,
  delivered_at  timestamptz,
  delivery_fee  amount_try   NOT NULL DEFAULT 0,   -- the fee charged, copied at placing (BR4)
  subtotal      amount_try   NOT NULL DEFAULT 0,   -- sum of the lines, kept by the line trigger
  discount      amount_try   NOT NULL DEFAULT 0,
  -- BR9: total = (lines - discount + delivery fee) * 1.20, rounded to the kuruş.
  -- A generated column cannot drift from the values it is computed from.
  total         numeric(10,2) GENERATED ALWAYS AS (round((subtotal - discount + delivery_fee) * 1.20, 2)) STORED,
  -- The delivery address must belong to the ordering customer.
  FOREIGN KEY (customer_id, address_no) REFERENCES customer_address (customer_id, address_no) ON DELETE RESTRICT,
  CONSTRAINT order_discount_within_amount CHECK (discount <= subtotal + delivery_fee),
  -- Timestamps follow the status (BR3).
  CONSTRAINT order_placed_has_times CHECK (status NOT IN ('PLACED', 'PREPARING', 'ON_THE_WAY', 'DELIVERED')
         OR (placed_at IS NOT NULL AND promised_at IS NOT NULL)),
  CONSTRAINT order_cart_not_placed CHECK (status <> 'CART' OR placed_at IS NULL),
  CONSTRAINT order_dispatched_iff_on_the_way CHECK ((status IN ('ON_THE_WAY', 'DELIVERED')) = (courier_id IS NOT NULL AND dispatched_at IS NOT NULL)),
  CONSTRAINT order_delivered_at_iff_delivered CHECK ((status = 'DELIVERED') = (delivered_at IS NOT NULL)),
  CONSTRAINT order_time_order CHECK (placed_at >= created_at AND promised_at > placed_at
                                    AND dispatched_at >= placed_at AND delivered_at > dispatched_at)
);

-- Weak entity of customer_order. Deleting an order deletes its lines; the
-- trigger on customer_order allows that only for orders in CART (BR10).
CREATE TABLE order_line (
  order_id     integer    NOT NULL REFERENCES customer_order ON DELETE CASCADE,
  line_no      smallint   NOT NULL CHECK (line_no > 0),
  menu_item_id integer    NOT NULL REFERENCES menu_item ON DELETE RESTRICT,
  quantity     integer    NOT NULL CHECK (quantity > 0),
  unit_price   amount_try NOT NULL CHECK (unit_price > 0),   -- price charged (BR4)
  PRIMARY KEY (order_id, line_no),
  UNIQUE (order_id, menu_item_id)
);

CREATE TABLE payment (
  payment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  order_id   integer        NOT NULL REFERENCES customer_order ON DELETE RESTRICT,
  method     payment_method NOT NULL,
  amount     amount_try     NOT NULL CHECK (amount > 0),
  paid_at    timestamptz    NOT NULL
);

CREATE TABLE refund (
  refund_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  payment_id  integer     NOT NULL REFERENCES payment ON DELETE RESTRICT,
  amount      amount_try  NOT NULL CHECK (amount > 0),
  refunded_at timestamptz NOT NULL,
  reason      text        NOT NULL
);

-- Wallet ledger (balance = sum of amounts). A wallet payment or refund points
-- to the payment or refund it belongs to.
CREATE TABLE wallet_transaction (
  txn_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id integer         NOT NULL REFERENCES customer ON DELETE RESTRICT,
  kind        wallet_txn_kind NOT NULL,
  amount      numeric(10,2)   NOT NULL CHECK (amount <> 0),
  created_at  timestamptz     NOT NULL,
  payment_id  integer UNIQUE  REFERENCES payment ON DELETE RESTRICT,
  refund_id   integer UNIQUE  REFERENCES refund  ON DELETE RESTRICT,
  CONSTRAINT wallet_txn_sign_by_kind  CHECK ((kind NOT IN ('TOP_UP', 'REFUND') OR amount > 0) AND (kind <> 'PAYMENT' OR amount < 0)),
  CONSTRAINT wallet_txn_payment_link  CHECK ((kind = 'PAYMENT') = (payment_id IS NOT NULL)),
  CONSTRAINT wallet_txn_refund_link   CHECK (refund_id IS NULL OR kind = 'REFUND')
);

CREATE TABLE review (
  review_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  order_id   integer     NOT NULL UNIQUE REFERENCES customer_order ON DELETE RESTRICT,
  rating     smallint    NOT NULL CHECK (rating BETWEEN 1 AND 5),
  comment    text,
  created_at timestamptz NOT NULL
);

-- ---------------------------------------------------------------------------
-- Stock ledger (BR6) and audit log (BR11)
-- ---------------------------------------------------------------------------
CREATE TABLE stock_movement (
  movement_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  branch_id     integer       NOT NULL,
  ingredient_id integer       NOT NULL,
  kind          movement_kind NOT NULL,
  quantity      quantity      NOT NULL CHECK (quantity <> 0),   -- signed: + into stock, - out of stock
  moved_at      timestamptz   NOT NULL,
  po_id         integer,
  po_line_no    smallint,
  order_id      integer REFERENCES customer_order ON DELETE RESTRICT,
  batch_id      integer REFERENCES prep_batch     ON DELETE RESTRICT,
  note          text,
  -- Only a stock row that exists can move.
  FOREIGN KEY (branch_id, ingredient_id) REFERENCES branch_stock (branch_id, ingredient_id) ON DELETE RESTRICT,
  FOREIGN KEY (po_id, po_line_no) REFERENCES po_line (po_id, line_no) ON DELETE RESTRICT,
  -- The sign follows the kind.
  CONSTRAINT movement_sign_by_kind CHECK ((kind NOT IN ('RECEIPT', 'PREP_IN') OR quantity > 0)
                                    AND (kind NOT IN ('ORDER_USAGE', 'PREP_OUT', 'WASTE') OR quantity < 0)),
  -- Each kind points to its source document, and only to it.
  CONSTRAINT movement_receipt_has_po_line CHECK ((kind = 'RECEIPT') = (po_id IS NOT NULL AND po_line_no IS NOT NULL)),
  CONSTRAINT movement_po_line_complete    CHECK ((po_id IS NULL) = (po_line_no IS NULL)),
  CONSTRAINT movement_usage_has_order     CHECK ((kind = 'ORDER_USAGE') = (order_id IS NOT NULL)),
  CONSTRAINT movement_prep_has_batch      CHECK ((kind IN ('PREP_IN', 'PREP_OUT')) = (batch_id IS NOT NULL))
);

CREATE TABLE audit_log (
  log_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name text        NOT NULL,
  row_key    text        NOT NULL,
  operation  text        NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
  old_values jsonb,
  new_values jsonb,
  changed_by text        NOT NULL DEFAULT current_user,
  changed_at timestamptz NOT NULL DEFAULT now()
);
