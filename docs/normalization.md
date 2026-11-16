# Part B — Normalization

## B2. Normalizing the legacy export (legacy_orders)

Before the new system, every branch kept its orders in one spreadsheet, one row
per order line:

```text
legacy_orders(order_no, order_time, branch_code, branch_name, customer_no,
              customer_name, customer_phones, delivery_district, delivery_fee,
              courier_id, courier_name, item_code, item_name, menu_price,
              unit_price, quantity)
```

Given functional dependencies (labels used throughout this section):

```text
F1  order_no                       → order_time, branch_code, customer_no,
                                     delivery_district, courier_id
F2  customer_no                    → customer_name, customer_phones
F3  branch_code                    → branch_name
F4  courier_id                     → courier_name
F5  branch_code, delivery_district → delivery_fee
F6  item_code                      → item_name, menu_price
F7  order_no, item_code            → unit_price, quantity
```

### 1. First normal form

1NF requires every attribute value to be atomic. `customer_phones` violates
this: one cell holds a list such as `"0216 555 10 10, 0532 555 20 20"`.
The database sees that list as one string, so it cannot answer "which customer
owns 0532 555 20 20?" with an equality test, cannot index a single number, and
cannot add or remove one number without rewriting the whole string.

Three standard fixes were considered:

| Option | Fix | Problem |
| --- | --- | --- |
| A | Repeat the whole row once per phone number | Every order line is stored once per phone; `phone` must join the key; `customer_no → phone` no longer holds and becomes a multivalued dependency `customer_no ↠ phone`, which BCNF does not remove (it needs 4NF) |
| B | Fixed columns `phone1`, `phone2` | A third number needs a schema change; NULLs for customers with one number; a lookup by number must check every column |
| C | Move the numbers to their own relation | None of the above |

**Chosen: option C.**

```text
customer_phone(customer_no, phone)        PK: (customer_no, phone)
```

`customer_phones` is removed from the export relation, and F2 becomes
`customer_no → customer_name`. The remaining relation is in 1NF:

```text
R(order_no, order_time, branch_code, branch_name, customer_no, customer_name,
  delivery_district, delivery_fee, courier_id, courier_name, item_code,
  item_name, menu_price, unit_price, quantity)                 -- 15 attributes
```

### 2. Candidate keys (attribute closures)

An attribute that appears on the right-hand side of no FD cannot be derived
from anything else, so it must belong to every candidate key. `order_no` and
`item_code` are the only such attributes. We test whether they are enough:

```text
{order_no, item_code}+
  start                     order_no, item_code
  F1                      + order_time, branch_code, customer_no, delivery_district, courier_id
  F2                      + customer_name
  F3                      + branch_name
  F4                      + courier_name
  F5                      + delivery_fee
  F6                      + item_name, menu_price
  F7                      + unit_price, quantity
  = all 15 attributes of R  →  superkey
```

Minimality: neither part alone determines R.

```text
{order_no}+  = {order_no, order_time, branch_code, customer_no, delivery_district,
                courier_id, customer_name, branch_name, courier_name, delivery_fee}
               missing: item_code, item_name, menu_price, unit_price, quantity
{item_code}+ = {item_code, item_name, menu_price}
```

**The only candidate key of R is `{order_no, item_code}`.** Any other superkey
must contain both attributes and is therefore not minimal.
Prime attributes: `order_no`, `item_code`. All other 13 attributes are non-prime.

### 3. 2NF, 3NF and BCNF decomposition

#### 3.1 Second normal form

2NF forbids a non-prime attribute that depends on only part of a candidate key
(a partial dependency).

Violations in R:

- **F1** `order_no → order_time, branch_code, customer_no, delivery_district, courier_id`:
  `order_no` is a proper subset of the key. Through F2–F5, `customer_name`,
  `branch_name`, `courier_name` and `delivery_fee` also depend on `order_no` alone.
- **F6** `item_code → item_name, menu_price`: `item_code` is a proper subset of the key.

Effect in the data: an order with five lines stores its time, customer, branch
and courier five times; an item's name and menu price are repeated on every
line that sells it.

Decomposition: each part of the key takes its closure into its own relation;
the full-key FD F7 stays with the key.

```text
R1 orders     (order_no, order_time, branch_code, customer_no, delivery_district,
               courier_id, customer_name, branch_name, courier_name, delivery_fee)
                                                          PK: order_no
R2 item       (item_code, item_name, menu_price)          PK: item_code
R3 order_line (order_no, item_code, unit_price, quantity) PK: (order_no, item_code)
               FK order_no → R1, FK item_code → R2
```

R1, R2 and R3 are in 2NF: R1 and R2 have single-attribute keys, so no partial
dependency is possible; in R3 the only FD is F7, whose left side is the whole key.

#### 3.2 Third normal form

3NF requires, for every non-trivial FD X → A, that X is a superkey or A is prime.

R2 and R3 already satisfy it: the left side of every FD is the key.

R1 (key `order_no`) has transitive dependencies. The left side of each is not a
superkey of R1, and each right side is non-prime:

- **F2** `customer_no → customer_name`
- **F3** `branch_code → branch_name`
- **F4** `courier_id → courier_name`
- **F5** `branch_code, delivery_district → delivery_fee`

Effect in the data: a customer with 30 orders stores the same name 30 times; a
new customer, branch or courier cannot be recorded before their first order;
deleting a customer's only order also loses the customer (update, insertion and
deletion anomalies).

Decomposition: each violating FD becomes its own relation; its left side stays
in R1 as a foreign key.

```text
R1a customer     (customer_no, customer_name)                  PK: customer_no
R1b branch       (branch_code, branch_name)                    PK: branch_code
R1c courier      (courier_id, courier_name)                    PK: courier_id
R1d district_fee (branch_code, delivery_district, delivery_fee)
                                                PK: (branch_code, delivery_district)
                                                FK branch_code → R1b
R1e orders       (order_no, order_time, branch_code, customer_no,
                  delivery_district, courier_id)               PK: order_no
                  FK customer_no → R1a, FK courier_id → R1c,
                  FK (branch_code, delivery_district) → R1d
```

Every relation is now in 3NF: in each one, the left side of every FD is its key.

#### 3.3 Boyce–Codd normal form

BCNF requires, for every non-trivial FD X → A, that X is a superkey; unlike 3NF
there is no exception for a prime A.

Checking each relation:

| Relation | Key | FDs that hold in it | Left side a superkey? |
| --- | --- | --- | --- |
| customer_phone | (customer_no, phone) | none non-trivial | — |
| customer | customer_no | F2 | yes |
| branch | branch_code | F3 | yes |
| courier | courier_id | F4 | yes |
| district_fee | (branch_code, delivery_district) | F5 | yes |
| orders | order_no | F1 | yes |
| item | item_code | F6 | yes |
| order_line | (order_no, item_code) | F7 | yes |

**No FD violates BCNF, so the BCNF step changes nothing.** No relation has a
non-key attribute that determines part of a key, which is the only situation in
which a 3NF relation fails BCNF (B3 shows such a case).

#### 3.4 Result

| Relation | Primary key | Foreign keys | Comes from |
| --- | --- | --- | --- |
| customer_phone(customer_no, phone) | (customer_no, phone) | customer_no → customer | 1NF |
| customer(customer_no, customer_name) | customer_no | — | F2 |
| branch(branch_code, branch_name) | branch_code | — | F3 |
| courier(courier_id, courier_name) | courier_id | — | F4 |
| district_fee(branch_code, delivery_district, delivery_fee) | (branch_code, delivery_district) | branch_code → branch | F5 |
| orders(order_no, order_time, branch_code, customer_no, delivery_district, courier_id) | order_no | customer_no → customer; courier_id → courier; (branch_code, delivery_district) → district_fee | F1 |
| item(item_code, item_name, menu_price) | item_code | — | F6 |
| order_line(order_no, item_code, unit_price, quantity) | (order_no, item_code) | order_no → orders; item_code → item | F7 |

Every attribute of the original 16 appears in at least one relation
(`customer_phones` as `customer_phone.phone`), and every FD F1–F7 lies entirely
inside one relation. Step 4 uses this to show that the decomposition is
lossless and dependency-preserving.

The relation names are working names for this exercise. In the final schema
`orders` becomes `food.customer_order`, `item` becomes `food.menu_item` and
`order_line` becomes `food.order_line`.

### 4. Lossless join and dependency preservation

### 5. Extra question (menu_price vs unit_price, stored delivery fee)

## B3. A 3NF-but-not-BCNF case (zone_courier)
