# ER model v1 — S3 Food Ordering (Lezzet Durağı)

Diagram: `docs/ER.pdf` (source `docs/er/er_v1.puml`, Chen notation, drawn with
PlantUML). This file lists the same model in text, with the reasons behind the
modelling decisions.

**Notation.** Rectangle = entity; double rectangle = weak entity; diamond =
relationship; double diamond = identifying relationship; underlined attribute =
key; double ellipse = multivalued; dashed ellipse = derived (stored, but
computed from other data). A thick line is **total** participation (every
entity takes part), a thin line **partial**. `1`, `N`, `M` on the lines are the
cardinality ratios. PlantUML cannot draw the dashed underline of a partial key,
so partial keys are labelled `(partial key)`.

## 1. Entity types (24)

| # | Entity | Key | Attributes | Notes |
| --- | --- | --- | --- | --- |
| 1 | BRANCH | branch_id | code, name, city, district, address, phone | 4 branches |
| 2 | DELIVERY_ZONE *(weak, owner BRANCH)* | district *(partial key)* | delivery_fee | the current fee tariff; F5 of Part B2 |
| 3 | EMPLOYEE | employee_id | full_name, phone, hire_date, monthly_wage | supertype |
| 4 | COURIER *(subtype)* | — (inherits) | vehicle_type, licence_plate | |
| 5 | COOK *(subtype)* | — (inherits) | kitchen_station | |
| 6 | COURIER_SHIFT | shift_id | starts_at, ends_at | |
| 7 | CUSTOMER | customer_id | full_name, phone, email, created_at, wallet_balance *(derived)* | phone and email are confidential (BR12) |
| 8 | CUSTOMER_ADDRESS *(weak, owner CUSTOMER)* | address_no *(partial key)* | label, city, district, street | |
| 9 | WALLET_TRANSACTION | txn_id | kind, amount, created_at | top-up, payment, refund, adjustment |
| 10 | CATEGORY | category_id | name | |
| 11 | MENU_ITEM | menu_item_id | code, name, menu_price, is_active | |
| 12 | INGREDIENT | ingredient_id | code, name, unit, batch_yield | batch_yield only for prepared ingredients |
| 13 | SUPPLIER | supplier_id | name, city, phone | |
| 14 | PURCHASE_ORDER | po_id | ordered_at, status | |
| 15 | PO_LINE *(weak, owner PURCHASE_ORDER)* | line_no *(partial key)* | ordered_qty, unit_price, received_qty *(derived)* | received in parts (BR8) |
| 16 | PREP_BATCH | batch_id | batches (N), status, planned_at, completed_at | BR7 |
| 17 | STOCK_MOVEMENT | movement_id | kind, quantity, moved_at | the stock ledger (BR6) |
| 18 | CAMPAIGN | campaign_id | code, kind, percent_off, min_subtotal, valid_from, valid_to, max_uses | |
| 19 | CUSTOMER_ORDER | order_id | status, created_at, placed_at, promised_at, delivery_fee, subtotal *(derived)*, discount, total *(derived)* | delivery_fee is the fee charged (BR4) |
| 20 | ORDER_LINE *(weak, owner CUSTOMER_ORDER)* | line_no *(partial key)* | quantity, unit_price | unit_price is the price charged (BR4) |
| 21 | PAYMENT | payment_id | method, amount, paid_at | card, cash, wallet |
| 22 | REFUND | refund_id | amount, refunded_at, reason | |
| 23 | REVIEW | review_id | rating, comment, created_at | rating 1–5 |
| 24 | AUDIT_LOG | log_id | table_name, row_key, old_values, new_values, changed_by, changed_at | written by the audit trigger (BR11) |

## 2. Relationship types

Cardinality is written as *left : right*; participation as **T** (total) or
P (partial) for the left and right entity.

| Relationship | Left | Right | Card. | Partic. | Attributes | Reason for participation |
| --- | --- | --- | --- | --- | --- | --- |
| WORKS_AT | EMPLOYEE | BRANCH | N : 1 | **T** / P | | every employee belongs to one branch |
| MANAGES *(recursive)* | EMPLOYEE (manager) | EMPLOYEE (subordinate) | 1 : N | P / P | | branch managers have no manager |
| ZONE_OF *(identifying)* | BRANCH | DELIVERY_ZONE | 1 : N | P / **T** | | a zone exists only for its branch |
| WORKS_SHIFT | COURIER | COURIER_SHIFT | 1 : N | P / **T** | | a shift belongs to one courier; the branch is the courier's branch |
| HAS_ADDRESS *(identifying)* | CUSTOMER | CUSTOMER_ADDRESS | 1 : N | **T** / **T** | | "customers have one or more saved addresses" |
| HAS_TXN | CUSTOMER | WALLET_TRANSACTION | 1 : N | P / **T** | | |
| IN_CATEGORY | MENU_ITEM | CATEGORY | N : 1 | **T** / P | | |
| RECIPE *(M:N)* | MENU_ITEM | INGREDIENT | M : N | **T** / P | quantity_per_portion | "a recipe for every menu item" |
| PREP_RECIPE *(recursive M:N)* | INGREDIENT (prepared) | INGREDIENT (component) | M : N | P / P | quantity_per_batch | only prepared ingredients have one |
| OFFERS *(M:N)* | SUPPLIER | INGREDIENT | M : N | **T** / P | price, lead_time_days, is_preferred | a supplier sells at least one ingredient |
| STOCKS *(M:N)* | BRANCH | INGREDIENT | M : N | P / P | on_hand *(derived)*, reserved, reorder_level | current stock per branch (BR1) |
| PO_FROM | PURCHASE_ORDER | SUPPLIER | N : 1 | **T** / P | | |
| PO_FOR | PURCHASE_ORDER | BRANCH | N : 1 | **T** / P | | |
| PO_HAS_LINE *(identifying)* | PURCHASE_ORDER | PO_LINE | 1 : N | **T** / **T** | | a purchase order has at least one line |
| PO_BUYS | PO_LINE | INGREDIENT | N : 1 | **T** / P | | |
| PREP_AT | PREP_BATCH | BRANCH | N : 1 | **T** / P | | |
| PRODUCES | PREP_BATCH | INGREDIENT | N : 1 | **T** / P | | the prepared ingredient |
| MOVES_AT | STOCK_MOVEMENT | BRANCH | N : 1 | **T** / P | | |
| MOVES_ITEM | STOCK_MOVEMENT | INGREDIENT | N : 1 | **T** / P | | |
| RECEIPT_OF | STOCK_MOVEMENT | PO_LINE | N : 1 | P / P | | only receipt movements |
| USAGE_FOR | STOCK_MOVEMENT | CUSTOMER_ORDER | N : 1 | P / P | | only order-usage movements |
| PREP_MOVE | STOCK_MOVEMENT | PREP_BATCH | N : 1 | P / P | | only prep in/out movements |
| PLACED_BY | CUSTOMER_ORDER | CUSTOMER | N : 1 | **T** / P | | |
| ORDERED_AT | CUSTOMER_ORDER | BRANCH | N : 1 | **T** / P | | |
| DELIVER_TO | CUSTOMER_ORDER | CUSTOMER_ADDRESS | N : 1 | **T** / P | | the address must belong to the ordering customer |
| USES | CUSTOMER_ORDER | CAMPAIGN | N : 1 | P / P | | at most one campaign per order |
| ORDER_HAS_LINE *(identifying)* | CUSTOMER_ORDER | ORDER_LINE | 1 : N | P / **T** | | an order in CART may still be empty |
| LINE_ITEM | ORDER_LINE | MENU_ITEM | N : 1 | **T** / P | | |
| PAYS | PAYMENT | CUSTOMER_ORDER | N : 1 | **T** / P | | |
| REFUNDS | REFUND | PAYMENT | N : 1 | **T** / P | | |
| DELIVERS | COURIER | CUSTOMER_ORDER | 1 : N | P / P | dispatched_at, delivered_at | an order has at most one delivery |
| REVIEWS | REVIEW | CUSTOMER_ORDER | 1 : 1 | **T** / P | | at most one review per delivered order |

## 3. The modelling cases the scenario asks for

**Weak entities.** ORDER_LINE is identified by its order and a line number, and
CUSTOMER_ADDRESS by its customer and an address number. Neither can exist
without its owner, and their numbers are unique only within the owner. PO_LINE
and DELIVERY_ZONE are weak in the same way.

**M:N relationships with attributes.** RECIPE (menu item–ingredient, with
quantity_per_portion) and OFFERS (supplier–ingredient, with price, lead time and
the preferred flag). The attributes belong to the pair, not to either entity:
the same ingredient has a different quantity in each dish and a different price
from each supplier. STOCKS and PREP_RECIPE are further examples.

**Recursive relationships.** MANAGES links an employee (manager) to the
employees they manage. PREP_RECIPE links a prepared ingredient (köfte mix) to
the ingredients it is made of (minced meat, onion…), so INGREDIENT plays two
roles in the same relationship.

**Specialization.** EMPLOYEE is specialized into COURIER and COOK. The
specialization is **disjoint** (a courier is not a cook) and **partial**
(cashiers and branch managers are neither).

Two ways to map it were considered:

| Option | Tables | How "a delivery points to a courier" is enforced |
| --- | --- | --- |
| **A. Supertype + one table per subtype (chosen)** | `employee`, `courier(employee_id PK/FK, vehicle_type, licence_plate)`, `cook(employee_id PK/FK, kitchen_station)` | the delivery's foreign key references `courier`, so only a courier can be stored: a declarative guarantee |
| B. One table with a type column and nullable columns | `employee(…, kind, vehicle_type NULL, licence_plate NULL, kitchen_station NULL)` + `CHECK`s per kind | a foreign key to `employee` accepts any employee; checking that it is a courier needs a trigger, or a composite FK on `(employee_id, kind)` with a `kind = 'COURIER'` column copied into the delivery |

Option A is chosen. The scenario stresses that a delivery must point to a
courier, and in A this is an ordinary foreign key. Courier shifts reference
`courier` in the same way. The cost is one extra join to read a courier's name,
and keeping the subtypes disjoint, which needs a small check (for example a
trigger, or a `kind` column in `employee` with a composite FK from each subtype).
Option B would be simpler to query but would move the most important rule out
of the keys into procedural code.

## 4. Design notes

- **Fees and prices.** DELIVERY_ZONE.delivery_fee and MENU_ITEM.menu_price are
  the current values. CUSTOMER_ORDER.delivery_fee and ORDER_LINE.unit_price are
  the values charged and never change (BR4; Part B2, step 5).
- **Derived attributes.** wallet_balance, on_hand, received_qty, subtotal and
  total can be computed from other rows (wallet transactions, stock movements,
  receipts, order lines). They are stored and kept up to date by triggers and
  procedures, so that rules such as BR1 can be checked with a simple `CHECK`.
  Each stored value has a consistency query (for example query 8).
- **No branch on COURIER_SHIFT.** A courier works only for their own branch
  (assumption 15), so the branch of a shift is the courier's branch. Storing it
  again would add a transitive dependency.
- **DELIVER_TO.** The address of an order must belong to the customer who placed
  it. The ER diagram cannot express this; in the schema, the order references
  `(customer_id, address_no)` with one composite foreign key, which enforces it.
- **One phone per customer.** The legacy export stored several phone numbers
  per customer, and Part B2 normalizes them into `customer_phone`. The new
  system keeps a single contact phone: the scenario names `customer.phone` as
  one confidential column (BR12), and an order needs only one number to call.
  When legacy data is migrated, the first number of each list becomes
  `customer.phone`. A multivalued phone (a separate `customer_phone` table)
  would also be correct, but would make the confidential data span two tables.
- **B3 (`zone_courier`)** is a normalization exercise and is not part of the
  model; delivery responsibility is decided per order by the dispatcher.
