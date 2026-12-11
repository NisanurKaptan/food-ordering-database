# Security — roles and privileges (Part I)

Source: `sql/05_security.sql`. Tests: `sql/21_security_tests.sql`.

## Roles

| Role | Login | Actor |
| --- | --- | --- |
| `food_admin` | no | Administrator; owns the SECURITY DEFINER routines |
| `order_clerk` | no | Call centre and website |
| `kitchen_clerk` | no | Branch kitchen |
| `dispatcher` | no | Courier dispatch |
| `purchasing_officer` | no | Purchasing |
| `support_agent` | no | Customer support |
| `auditor` | no | Read-only inspection |
| `demo_order_clerk` | yes | Demo user, member of `order_clerk` |
| `demo_kitchen_clerk` | yes | Demo user, member of `kitchen_clerk` |

`PUBLIC` has no privilege in schema `food`: no `USAGE` on the schema and no
`EXECUTE` on any function or procedure.

## Privilege matrix

Generated from the system catalog after a build (so it shows what the database
grants, not what was intended). S = SELECT, I = INSERT, U = UPDATE, D = DELETE,
X = EXECUTE. A letter with columns in brackets is a column privilege. `food_admin`
owns the procedures, so it can always execute them.

| Object | food_admin | order_clerk | kitchen_clerk | dispatcher | purchasing_officer | support_agent | auditor |
| --- | --- | --- | --- | --- | --- | --- | --- |
| audit_log | IS |  |  |  |  |  | S |
| branch | DISU | S | S | S | S | S | S |
| branch_stock | DISU | S | S |  | S |  | S |
| campaign | DISU | S |  |  |  |  | S |
| category | DISU | S | S | S | S | S | S |
| cook | DISU |  |  |  |  |  | S |
| courier | DISU |  |  | S |  |  | S |
| courier_shift | DISU |  |  | IS U(ends_at) |  |  | S |
| customer | DISU | I(email, full_name, phone) S(created_at, customer_id, full_name, wallet_balance) U(wallet_balance) |  |  |  | S U(wallet_balance) | S |
| customer_address | DISU | ISU |  |  |  | S | S |
| customer_order | DISU | DS I(address_no, branch_id, campaign_id, customer_id) |  | S |  | S | S |
| delivery_zone | DISU | S |  | S |  |  | S |
| employee | DISU |  |  | S(branch_id, employee_id, full_name, kind) |  |  | S |
| ingredient | DISU | S | S | S | S | S | S |
| menu_item | DISU | S | S | S | S | S | S |
| order_line | DISU | DS I(line_no, menu_item_id, order_id, quantity) U(quantity) | S |  |  | S | S |
| payment | DISU | IS |  |  |  | S | S |
| po_line | DISU |  |  |  | S I(ingredient_id, line_no, ordered_qty, po_id, unit_price) |  | S |
| prep_batch | DISU |  | S |  |  |  | S |
| prep_recipe_line | DISU |  | S |  |  |  | S |
| purchase_order | DISU |  |  |  | S I(branch_id, ordered_at, supplier_id) |  | S |
| recipe_line | DISU | S | S |  |  |  | S |
| refund | DISU |  |  |  |  | IS | S |
| review | DISU |  |  |  |  | S | S |
| stock_movement | IS |  |  |  |  |  | S |
| supplier | DISU |  |  |  | ISU |  | S |
| supplier_offer | DISU |  |  |  | DISU |  | S |
| wallet_transaction | DISU | IS |  |  |  | IS | S |
| v_customer_directory | DISU | S |  |  |  | S | S |
| v_menu_availability | DISU | S | S |  |  |  | S |
| v_monthly_sales | DISU |  |  |  |  |  | S |
| v_open_orders | DISU |  | S | S |  |  | S |
| v_planned_prep_batches | DISU |  | ISU |  |  |  | S |
| v_stock_status | DISU |  | S |  | S |  | S |
| cancel_order() | X | X |  |  |  |  |  |
| complete_prep_batch() | X |  | X |  |  |  |  |
| deliver_order() | X |  |  | X |  |  |  |
| dispatch_order() | X |  |  | X |  |  |  |
| order_requirements() | X | X | X |  |  | X | X |
| order_total() | X | X | X |  |  | X | X |
| place_order() | X | X |  |  |  |  |  |
| portions_available() | X | X | X |  |  | X | X |
| receive_purchase_order_line() | X |  |  |  | X |  |  |
| record_stock_change() | X |  | X |  |  |  |  |
| start_preparing() | X |  | X |  |  |  |  |

Trigger functions are left out of the matrix: a trigger runs whenever its
table changes, whatever the role's `EXECUTE` privilege.

## Design decisions

**Balance tables change only inside procedures.** No clerk role has `INSERT`,
`UPDATE` or `DELETE` on `branch_stock` or `stock_movement`, and none has
`UPDATE` on `customer_order`. Stock and order status change only in
`place_order`, `cancel_order`, `start_preparing`, `dispatch_order`,
`deliver_order`, `receive_purchase_order_line`, `complete_prep_batch` and
`record_stock_change`.

The four helper procedures (`cancel_order`, `start_preparing`, `deliver_order`,
`record_stock_change`) are not required by the scenario. They exist because a
privilege works on a whole column: `UPDATE (status)` would let a clerk move an
order from `CART` to `PLACED` without `place_order`, so without any
reservation. Trigger 2 allows that transition, because `place_order` makes it.

**SECURITY DEFINER with `SET search_path = food, pg_temp`.** A SECURITY DEFINER
routine runs with its owner's privileges. Its body names tables without the
schema, so the names are looked up along the search path. If the routine took
the caller's search path, a caller could create `pg_temp.branch_stock` (every
role may create temporary tables), put `pg_temp` first, and the procedure
would read the fake table with the owner's rights. The fixed search path
resolves every name in `food`, and puts `pg_temp` last so that it can never
shadow a real table. `sql/21_security_tests.sql` runs exactly this attack: the
order clerk's fake `branch_stock` with a billion of everything is ignored, and
`place_order` still reports the real shortage.

**The routines belong to `food_admin`, not to the build role.** The build role
is usually a superuser. A SECURITY DEFINER routine owned by a superuser would
run every statement as superuser; owned by `food_admin`, a mistake in it can do
at most what the administrator can do.

**Three trigger functions are SECURITY DEFINER too.** `trg_order_line_subtotal`
updates `customer_order.subtotal` when an order clerk edits a line, and
`trg_payment_within_total` / `trg_refund_within_payment` lock the order or
payment row with `FOR UPDATE`, which needs `UPDATE` privilege. The clerk roles
have neither, by design. The audit trigger is **not** SECURITY DEFINER: inside
one, `current_user` is the owner, and the audit log would name `food_admin`
for every change instead of the role that made it.

**The audit log and the stock ledger are append-only, the administrator
included.** `food_admin` has `INSERT` and `SELECT` on `audit_log` and
`stock_movement`, but no `UPDATE` or `DELETE`. Whoever is audited must not be
able to edit the log. (A superuser still can; that is outside what grants can
control.)

**Confidential data (BR12).** `customer.phone` and `customer.email` are
readable only by `support_agent`, `food_admin` and the `auditor` (who reads
everything by the scenario's definition). `order_clerk` has column privileges
on the other customer columns and reads `v_customer_directory`, which shows no
e-mail and only the last four digits of the phone. It may still *insert* a
phone and an e-mail when it registers a customer: writing a value is not
reading it back.

**BR4 by privilege.** The order clerk can insert an order line but not its
`unit_price` column, so the price always comes from the menu (trigger 3).

**Views and functions.** A view reads its tables with its owner's privileges.
A function called *inside* a view does not: it runs with the caller's
privileges. `v_menu_availability` calls `portions_available`, so its readers
need `SELECT` on `recipe_line` and `branch_stock`; read access to both is
therefore granted to the order and kitchen clerks.

## Known limitations

- An order clerk can change the lines of an order that is already `PLACED`;
  the reservation then no longer matches the lines. Rejecting such changes in
  the line trigger would also reject the seed, which inserts finished orders
  with their lines.
- `customer.wallet_balance` is updated by the order clerk and the support agent
  next to the wallet transaction they insert, not by a procedure. The scenario
  names only the stock table and reservations as balance tables; concurrency
  experiment G2.1 uses exactly this direct update.
- The demo login users have no password; set one with `\password` if the
  server's `pg_hba.conf` requires it.
