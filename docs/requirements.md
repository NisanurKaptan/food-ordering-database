# Requirements — S3 Food Ordering (Lezzet Durağı)

Lezzet Durağı is a chain of home-cooking and grill restaurants with four
branches: Istanbul Kadıköy, Istanbul Beşiktaş, Ankara Çankaya and Izmir
Alsancak. Customers order on the chain's website or through its call centre;
the food is cooked in the branch and delivered by the chain's own couriers.
The database keeps the menu and recipes, ingredient stock per branch,
purchasing, orders and payments, customer wallets, couriers and staff.

All objects live in schema `food`.

## 1. Scope

In scope:

- menu, categories, recipes and prep recipes;
- ingredient stock per branch, kept as a ledger of stock movements;
- suppliers, supplier offers, purchase orders and partial deliveries;
- customers, their addresses and prepaid wallets;
- orders, order lines, campaigns, payments and refunds;
- couriers, courier shifts, deliveries and reviews;
- employees, managers and wages;
- an audit log of price and wage changes.

Out of scope: the website's user interface, the card payment gateway, courier
GPS tracking, payroll, and accounting beyond payments and refunds.

## 2. Actors and their main tasks

The scenario names six actors. Each maps to one database role; the role list
also has an `auditor`, which is not an actor in the story but is required for
read-only inspection.

| Actor | Role | Main tasks |
| --- | --- | --- |
| Order clerk (call centre) | `order_clerk` | Register a customer and their addresses for a phone order. Build an order in CART: choose the branch and address, add lines, apply a campaign. Check what the branch can still cook (`v_menu_availability`). Place the order (`place_order`). Record payments (card, cash at the door, wallet) and wallet top-ups. Cancel an order that is still in CART or PLACED. |
| Kitchen clerk | `kitchen_clerk` | Follow the branch's open orders (`v_open_orders`) and move them from PLACED to PREPARING. Plan prep batches and complete them (`complete_prep_batch`). Record waste and stock-count adjustments. Watch stock levels (`v_stock_status`). |
| Dispatcher | `dispatcher` | Open and close courier shifts. Assign a courier to a prepared order (`dispatch_order`), which moves it to ON_THE_WAY. Record the delivery time, which moves the order to DELIVERED. Follow late deliveries. |
| Purchasing officer | `purchasing_officer` | Maintain suppliers and their offers (price, lead time, preferred flag). Find ingredients below their reorder level. Create purchase orders for a branch. Receive deliveries, possibly in parts (`receive_purchase_order_line`). |
| Customer support agent | `support_agent` | The only actor besides the administrator who reads customers' phone numbers and e-mail addresses (BR12). Handle complaints, record refunds to a payment or to the wallet, and read reviews. |
| Administrator | `food_admin` | Maintain master data: branches, employees and wages, categories, menu items and menu prices, ingredients, recipes and prep recipes, delivery-fee tariffs and campaigns. Manage roles and users. |
| Auditor (role only) | `auditor` | Read every table, view and the audit log; change nothing. |

## 3. Assumptions

The scenario leaves the following points open. Each assumption below is a
design decision of this project.

**Orders and statuses**

1. An order belongs to exactly one branch and is delivered to exactly one of the
   customer's own saved addresses. Orders are delivered only within the city of
   their branch (given); a customer in another city can register and save
   addresses but cannot place an order yet.
2. Ingredients are **reserved** when the order is placed (BR2). When the order
   moves to PREPARING, the reservation is released and one *order usage* stock
   movement per ingredient is written. A cancelled order (only possible from
   CART or PLACED, BR3) therefore never consumes stock. Every order that reaches
   PREPARING is delivered, which matches the scenario's note that every
   delivered order writes one usage row per ingredient.
3. The promised delivery time is set when the order is placed.

**Prices, fees and campaigns**

4. All amounts are in Turkish lira (TRY) with two decimals; VAT is 20 % and
   totals are rounded to the kuruş (BR9).
5. The delivery fee depends on the branch and the delivery district
   (a branch–district tariff). When an order is placed, the current fee is
   copied into the order and never changes afterwards (BR4; see Part B2, step 5).
6. An order uses **at most one** campaign.
7. A campaign is either a percentage discount on the subtotal with a minimum
   subtotal, or free delivery. Free delivery is stored as a discount equal to
   the delivery fee, so BR9's formula `(lines − discount + fee) × 1.20` covers
   both kinds.
8. A campaign use is counted for every order that uses the campaign and is not
   CANCELLED or still in CART.

**Payments and wallets**

9. An order can be paid with several payments of different methods (card, cash
   at the door, wallet). Every delivered order is fully paid (given). A refund
   is a separate row linked to the payment it refunds.
10. Paying from the wallet writes both a payment row for the order and a
    wallet transaction; a top-up is a wallet transaction with a positive amount.
    A wallet's balance equals the sum of its transactions and is never negative.

**Stock and purchasing**

11. Quantities are stored in the ingredient's unit (kg, l or pcs) with three
    decimals.
12. Each ingredient has a reorder level **per branch**.
13. For each ingredient exactly one supplier offer is marked preferred.
14. A purchase order is for one supplier and one branch; each of its lines can
    be received in several deliveries (BR8).

**Couriers and staff**

15. Every employee belongs to exactly one branch. A courier works only for their
    own branch. A branch manager has no manager (the top of the hierarchy is
    NULL).
16. A courier shift has a start time and an end time; a shift is *open* while
    its end time is NULL or in the future. A courier can be dispatched only
    during an open shift at the order's branch (BR5).
17. An order has at most one delivery, carried by one courier.
18. A customer can leave at most one review per delivered order, rated 1–5.

**Technical**

19. Times are stored as `timestamptz` and shown in Europe/Istanbul time.
20. The website is a client application. It connects with a login that is a
    member of `order_clerk` and uses the same procedures as the call centre.

## 4. Business rules and where they are enforced

The table below shows where each rule is enforced in the Final build and
where it is tested. `sql/20_tests.sql` has one section per rule (BR1–BR11);
`sql/21_security_tests.sql` tests BR12. The M2 version of this table listed
the planned enforcement; the implementation follows it, with the differences
noted in the table.

| Rule | Summary | Enforcement | Tested in |
| --- | --- | --- | --- |
| BR1 | Stock on hand per ingredient and branch is never negative. | `CHECK` constraints `branch_stock_on_hand_not_negative` and `branch_stock_reserved_within_on_hand`; `branch_stock` is changed only by trigger `stock_movement_apply` from the ledger. | 20_tests BR1 |
| BR2 | An order is placed only if every ingredient it needs is available; placing reserves it. | Procedure `place_order`: needs from `order_requirements`, one conditional `UPDATE … SET reserved = reserved + need WHERE on_hand - reserved >= need` per ingredient, in `ingredient_id` order (instead of the planned `SELECT … FOR UPDATE`: the check and the write are one statement). A shortage raises a message naming the ingredient. | 20_tests BR2; concurrency G2.3 |
| BR3 | Status moves only CART → PLACED → PREPARING → ON_THE_WAY → DELIVERED; CANCELLED only from CART or PLACED, releasing reservations. | Enum `order_status`; trigger `order_status_check` rejects other transitions; trigger `order_status_effects` releases reservations on cancel and turns them into `ORDER_USAGE` movements when preparing starts. Clerk roles change status only through procedures. | 20_tests BR3 |
| BR4 | Order lines keep their unit price and the order keeps its delivery fee. | `NOT NULL` columns; trigger `order_line_price` fills `unit_price` from the menu price; `place_order` copies the zone's fee. | 20_tests BR4 |
| BR5 | A courier carries at most 3 orders at once, only during an open shift at the order's branch. | Procedure `dispatch_order`: locks the courier row, then checks branch, open shift and the count of `ON_THE_WAY` orders. | 20_tests BR5; concurrency G2.4 |
| BR6 | Every stock change is a ledger row; current stock equals the sum of movements. | Ledger `stock_movement`; trigger `stock_movement_apply` updates `branch_stock`; trigger `stock_movement_immutable` rejects `UPDATE`/`DELETE`; no role but `food_admin` writes `branch_stock`. | 20_tests BR6; `perf/generate_perf_data.sql` checks it after 320,000 rows |
| BR7 | Completing N prep batches consumes and produces stock, all or nothing. | Procedure `complete_prep_batch`: `PREP_OUT` movements per recipe line, then `PREP_IN`; a shortage aborts the whole call. | 20_tests BR7 (rollback shown) |
| BR8 | A purchase order line is never received beyond the ordered quantity. | `CHECK` `po_line_received_within_ordered` and procedure `receive_purchase_order_line` (clear message, PO status update). | 20_tests BR8 |
| BR9 | Order total = (lines − discount + fee) × 1.20; payments ≤ total; refunds ≤ paid. | Generated column `total`; trigger `order_line_subtotal` recomputes the subtotal; triggers `payment_within_total` and `refund_within_payment` lock the parent row and check the sums. | 20_tests BR9 |
| BR10 | Referenced customers, suppliers, menu items and ingredients cannot be deleted; deleting a CART order deletes its lines. | Foreign keys `ON DELETE RESTRICT`; `order_line → customer_order ON DELETE CASCADE`; trigger `order_delete_only_cart`. | 20_tests BR10 |
| BR11 | Menu price and wage changes are logged with old value, new value, user and time. | Triggers `menu_item_price_audit` and `employee_wage_audit` (one generic function) write `jsonb` old/new values, `current_user` and `now()` to `audit_log`. | 20_tests BR11 |
| BR12 | Only support agents and administrators read customers' phone and e-mail. | Column privileges (`docs/security.md`); other roles read `v_customer_directory`, which hides the e-mail and masks the phone. | 21_security_tests |
