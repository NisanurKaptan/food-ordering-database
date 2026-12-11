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

The relation names are working names for this exercise. In the ER model and the
final schema, `orders` becomes `food.customer_order`, `item` becomes
`food.menu_item`, `order_line` becomes `food.order_line`, and `district_fee`
becomes the weak entity DELIVERY_ZONE of a branch (the current fee tariff;
see step 5 for why each order also stores the fee it was charged).
`customer_phone` describes how the legacy phone lists are normalized; the new
system keeps one contact phone per customer (`customer.phone`, the column BR12
names), as explained in `docs/er-model.md`.

### 4. Lossless join and dependency preservation

#### 4.1 Lossless join: argument with the common attributes

A decomposition of a relation into R₁ and R₂ is lossless if the common
attributes R₁ ∩ R₂ functionally determine R₁ or R₂, that is, if the attribute
the two parts are joined on is a key of at least one of them. Then each row of
the other part matches exactly one row, and the join cannot create spurious rows.

Every split made in step 3 is binary and passes this test:

| Split | Parts | Common attributes | Holds because | Key of |
| --- | --- | --- | --- | --- |
| 2NF (a) | R → orders₁ · rest | `order_no` | F1 (with F2–F5) | orders₁ |
| 2NF (b) | rest → item · order_line | `item_code` | F6 | item |
| 3NF (a) | orders₁ → customer · rest | `customer_no` | F2 | customer |
| 3NF (b) | rest → branch · rest | `branch_code` | F3 | branch |
| 3NF (c) | rest → courier · rest | `courier_id` | F4 | courier |
| 3NF (d) | rest → district_fee · orders | `branch_code, delivery_district` | F5 | district_fee |
| 1NF | phones → customer_phone | `customer_no` | — | see below |

Since each step is lossless, the whole sequence is lossless. The 1NF step is not
a projection but a change of representation: each phone list is split into rows
of `customer_phone`, and the list can be rebuilt by aggregating those rows per
`customer_no`.

In the schema, each common attribute is a foreign key that references the
primary key of the other relation, so the database itself guarantees the
"exactly one match" that the argument relies on.

#### 4.2 Lossless join: check on sample data

`normalization/b2_lossless_check.sql` runs the check on a constructed 9-row
sample in the shape of the old spreadsheet (the scenario gives the columns and
FDs but no rows), in temporary tables inside a transaction that is rolled back.
The rows are chosen to exercise the risky cases: a customer with two phone
numbers, the district Üsküdar served by two branches with different fees
(35.00 from KDK, 45.00 from BJK), and items sold at an old price and later at a
new menu price.

The script:

1. checks that the sample satisfies F1–F7,
2. builds the eight relations as `SELECT DISTINCT` projections of R,
3. joins them back on their common attributes, and
4. compares the result with R in both directions with `EXCEPT ALL`, which also
   counts duplicates, so a row that comes back twice is caught as well.

```sql
SELECT 'R minus join (rows lost)' AS direction, count(*) AS row_count
FROM (SELECT * FROM r EXCEPT ALL SELECT * FROM r_joined) x
UNION ALL
SELECT 'join minus R (spurious rows)', count(*)
FROM (SELECT * FROM r_joined EXCEPT ALL SELECT * FROM r) x;
```

The FD, lossless-join, phone and lossy-contrast results are also asserted: a
difference from the expected value raises an exception, and the `psql` command
ends with exit status 3. The row counts per relation are only printed.

Results (PostgreSQL 17.11):

| Check | Result |
| --- | --- |
| Rows violating F1–F7 in the sample | 0 for each FD |
| Rows per relation | r 9, customer_phone 5, customer 3, branch 2, courier 2, district_fee 4, orders 5, item 4, order_line 9 |
| R EXCEPT ALL join (rows lost) | **0** |
| join EXCEPT ALL R (spurious rows) | **0** |
| Customers whose phone set changed after the 1NF split | **0** |

Both directions are empty, so on this sample the join of the decomposition
returns exactly R.

**Contrast: a lossy design.** The same script also joins with a fee table that
forgets the branch, `(delivery_district, delivery_fee)`, so it must be joined on
`delivery_district` alone, which is not a key of either side. Every order line
delivered to Üsküdar then matches both fees:

| Check | Result |
| --- | --- |
| R EXCEPT ALL join (rows lost) | 0 |
| join EXCEPT ALL R (spurious rows) | **4** |

The four extra rows are the four Üsküdar order lines, each returned once with
the wrong branch's fee. A lossy join loses information by adding rows, not by
dropping them: after the join one can no longer tell which fee was real. This is
why F5 needs `branch_code` on its left side and why `district_fee` keeps both
attributes as its key.

#### 4.3 Dependency preservation

A decomposition preserves dependencies if the FDs that can be checked inside the
individual relations together imply all of F. Here every FD lies entirely inside
one relation, so each can be enforced by that relation's primary key alone,
without a join:

| FD | Relation that contains it | Enforced by |
| --- | --- | --- |
| F1 `order_no → order_time, branch_code, customer_no, delivery_district, courier_id` | orders | PK `order_no` |
| F2 `customer_no → customer_name` | customer | PK `customer_no` |
| F3 `branch_code → branch_name` | branch | PK `branch_code` |
| F4 `courier_id → courier_name` | courier | PK `courier_id` |
| F5 `branch_code, delivery_district → delivery_fee` | district_fee | PK `(branch_code, delivery_district)` |
| F6 `item_code → item_name, menu_price` | item | PK `item_code` |
| F7 `order_no, item_code → unit_price, quantity` | order_line | PK `(order_no, item_code)` |

The union of the projected FDs is F itself, so its closure equals F⁺ and the
decomposition is **dependency-preserving**. Together with 4.1 and 4.2, the
decomposition of `legacy_orders` is lossless, dependency-preserving and in BCNF.

### 5. Extra question (menu_price vs unit_price, stored delivery fee)

> Explain why menu_price and unit_price are different attributes, and why the
> new design stores the delivery fee charged on each order instead of looking it
> up with branch_code, delivery_district → delivery_fee (link to BR4).

**Short answer:** each pair describes two different facts. `menu_price` and the
fee table say what an item or a delivery costs *now*. `unit_price` and the
stored fee say what *this* order was actually charged. BR4 requires the second
fact to stay fixed after the first one changes.

#### 5.1 menu_price vs unit_price

The two attributes are determined by different keys, which already shows that
they are different facts:

| Attribute | Determined by | Meaning | Changes when |
| --- | --- | --- | --- |
| `menu_price` | F6 `item_code → menu_price` | the current price on the menu | the restaurant reprices the item |
| `unit_price` | F7 `order_no, item_code → unit_price` | the price charged on one order line | never, once the order is placed |

If `unit_price` were derivable from the item, `item_code → unit_price` would
hold. It does not: in the sample, Lahmacun (LHM) is sold at 60.00 on order 1001
and at 65.00 on order 1004, while its `menu_price` is 65.00. Storing
`unit_price` on the order line is therefore not redundancy and not a
normalization error; removing it would lose information.

What would go wrong without it, if every order read the price from the menu:

- After the price of Lahmacun rises from 60.00 to 65.00, order 1001 would
  suddenly be worth 2 × 65.00 instead of the 2 × 60.00 the customer paid.
- The stored order total and the payments would no longer match the lines,
  which breaks BR9 (total = lines − discount + fee, plus VAT; payments never
  exceed the total) and the consistency check of query 8.
- Monthly sales reports for the past would change every time the menu changes.

BR4 forbids exactly this: *"An order line stores the unit price at the time of
ordering, and the order stores the delivery fee it was charged. Changing a menu
price or a branch's delivery fee later never changes old orders."* In the schema,
the line-price trigger fills `unit_price` from the current `menu_price` when a
line is inserted without a price, and afterwards the two evolve independently.

#### 5.2 Storing the delivery fee charged on each order

The legacy export contains F5 `branch_code, delivery_district → delivery_fee`,
and the BCNF decomposition in step 3 moved it into `district_fee`. Looking the
fee up from there is correct only as long as the fee never changes. F5 is true
for one point in time: it describes the current tariff, not history.

Example: if the Kadıköy branch raises the fee for Moda from 25.00 to 30.00, a
lookup would make orders 1001 and 1005, which were charged 25.00, show 30.00.
Their totals, and with them BR9 and every past report, would change.

The new design therefore keeps two different attributes, as in 5.1:

| Attribute | Lives in | Determined by | Meaning |
| --- | --- | --- | --- |
| current fee | the branch–district tariff table | `branch_code, delivery_district → fee` | what a new order to that district will be charged |
| fee charged | the order (`food.customer_order`) | `order_no → delivery_fee` | what this order was charged |

This does not break BCNF in the order table. The only FD with
`delivery_fee` on its right side there is `order_no → delivery_fee`, whose left
side is the key. `branch_code, delivery_district → delivery_fee` does **not**
hold for the charged fee over time: two orders from the same branch to the same
district placed before and after a price change have different fees. So the
stored fee is a separate historical fact, not a copy that a join could replace.

An alternative would be a fee history with validity periods
(`branch_code, delivery_district, valid_from → fee`) and a lookup by
`order_time`. It also keeps history, but every total would need a range join,
a wrong or overlapping period would silently change old totals, and BR4 asks
explicitly that the order *stores* the fee it was charged. Storing the fee is
simpler and is what BR4 requires.

#### 5.3 Lesson for the design

The FDs of the legacy export describe a snapshot: a world in which prices never
change. In a system that keeps history, a price has two roles: the current
price (an attribute of the item or tariff) and the agreed price (an attribute of
the transaction). Normalization keeps the current price in one place; BR4 keeps
the agreed price on the transaction. Both decisions are correct at the same time.

## B3. A 3NF-but-not-BCNF case (zone_courier)

```text
zone_courier(district, branch_code, courier_id)
```

> A district can be served by several branches; for a given district and branch
> there is exactly one responsible courier, and each courier works for exactly
> one branch.

### Functional dependencies

```text
G1  district, branch_code → courier_id     (one responsible courier per district and branch)
G2  courier_id            → branch_code    (each courier works for exactly one branch)
```

FDs that do **not** hold:

- `district → branch_code`: a district can be served by several branches.
- `courier_id → district`: nothing limits a courier to one district. This
  design assumes a courier can be responsible for several districts of their
  branch (in the sample, K12 covers Üsküdar and Ortaköy).

### Candidate keys

`district` appears on no right-hand side, so it belongs to every key. It is not
a key on its own: `{district}+ = {district}`.

```text
{district, branch_code}+ = {district, branch_code, courier_id}   (G1)              → key
{district, courier_id}+  = {district, courier_id, branch_code}   (G2, then G1)     → key
{branch_code, courier_id}+ = {branch_code, courier_id}           (no district)     → not a key
```

**Candidate keys: `{district, branch_code}` and `{district, courier_id}`.**
Both are minimal, since no single attribute is a key. Every attribute appears in
some key, so all three attributes are prime.

### In 3NF

3NF requires, for every non-trivial FD X → A, that X is a superkey **or A is prime**.

- G1: `{district, branch_code}` is a key. ✓
- G2: `courier_id` is not a superkey, but `branch_code` is prime (part of the
  key `{district, branch_code}`). ✓ by the prime exception.

The relation is in 3NF. It is also in 2NF, since there are no non-prime attributes.

### Not in BCNF

BCNF drops the prime exception: every X → A needs X to be a superkey.
**G2 `courier_id → branch_code` violates BCNF**, because `courier_id` alone is not a superkey.

Effect in the data: a courier's branch is repeated in every row for every
district they cover. If K12 moved from BJK to KDK, every K12 row would have to
be updated; missing one leaves K12 in two branches at once.

### Decomposition to BCNF

Decompose on the violating FD G2:

```text
courier_branch   (courier_id, branch_code)     PK: courier_id
district_courier (district, courier_id)        PK: (district, courier_id)
                                               FK courier_id → courier_branch
```

Both are in BCNF: in each, the only non-trivial FD has the key on its left side.
The decomposition is lossless, because the common attribute `courier_id` is the
key of `courier_branch` (G2).

### The FD that is lost

**G1 `district, branch_code → courier_id` is no longer enforceable inside one
table.** Its attributes are split across both relations: `branch_code` is only
in `courier_branch`, and `district` is only in `district_courier`. Checking it
needs a join.

`normalization/b3_zone_courier_check.sql` shows the consequence. With the BCNF
tables, inserting `(Moda, K09)` next to `(Moda, K07)` is accepted, because each
table on its own stays valid. Only the join reveals that Moda now has two
responsible KDK couriers:

| district | branch_code | couriers |
| --- | --- | --- |
| Moda | KDK | K07, K09 |

This is the price of BCNF here: it removes the redundancy of G2 but loses
dependency preservation for G1. Some relations have no decomposition that is
both in BCNF and dependency-preserving; this is one of them.

### What to do about it

| Option | How G1 is enforced | How G2 is enforced | Drawback |
| --- | --- | --- | --- |
| A. BCNF tables + trigger | A trigger on `district_courier` joins `courier_branch` and rejects a second courier of the same branch for the district | PK of `courier_branch` | Procedural code; two concurrent inserts can both pass the check (a write skew) unless the trigger locks the rows it reads |
| **B. Keep the 3NF table, add a composite FK (chosen)** | `PRIMARY KEY (district, branch_code)` | `FOREIGN KEY (courier_id, branch_code) REFERENCES courier (courier_id, branch_code)`, where `courier_id` is the key of `courier` | `branch_code` is stored redundantly in `zone_courier`, but the FK makes it impossible for that copy to disagree with the courier's branch |
| C. Keep the 3NF table without the FK | Primary key | Not enforced | A courier can appear under two branches; this is exactly the anomaly BCNF warns about |

**Chosen: option B.** Every rule is declarative, so the database enforces it
for every writer and under concurrency, and no trigger is needed. The redundancy
is harmless because it is controlled: `courier` holds the only real copy of
`courier_id → branch_code`, and the composite FK forces `zone_courier` to agree
with it. Moving a courier to another branch is a deliberate change that the FK
blocks until the courier's zone rows are reassigned.

```sql
CREATE TABLE courier (
  courier_id  text NOT NULL,
  branch_code text NOT NULL,
  CONSTRAINT courier_pk            PRIMARY KEY (courier_id),
  CONSTRAINT courier_branch_unique UNIQUE (courier_id, branch_code)  -- target of the composite FK
);

CREATE TABLE zone_courier (
  district    text NOT NULL,
  branch_code text NOT NULL,
  courier_id  text NOT NULL,
  CONSTRAINT zc_g1_pk       PRIMARY KEY (district, branch_code),     -- G1, candidate key 1
  CONSTRAINT zc_key2_unique UNIQUE (district, courier_id),           -- candidate key 2
  CONSTRAINT zc_g2_fk       FOREIGN KEY (courier_id, branch_code)
                            REFERENCES courier (courier_id, branch_code)  -- G2
);
```

Test results from the script (PostgreSQL 17.11). Each test checks the **name**
of the constraint that rejected the row, so a test cannot pass because some
other constraint happened to fire. Each test also undoes its own insert, so the
result does not depend on the order of the tests (checked by running them in a
different order).

| Insert | Breaks | Expected | Result |
| --- | --- | --- | --- |
| `(Moda, KDK, K09)`: a second KDK courier for Moda | G1 | `zc_g1_pk` | rejected by `zc_g1_pk` → **PASS** |
| `(Beyoğlu, BJK, K07)`: K07 listed under BJK, but K07 works for KDK | G2 | `zc_g2_fk` | rejected by `zc_g2_fk` → **PASS** |
| `(Moda, BJK, K12)`: BJK also serves Moda with its own courier | nothing | accepted | accepted → **PASS** |
| `(Moda, BJK, K07)`: `(Moda, K07)` already exists **and** K07 is not a BJK courier | key 2 and G2 | `zc_key2_unique` | rejected by `zc_key2_unique` → **PASS** |

The last row breaks two rules at once, and only one is reported. PostgreSQL
checks unique and primary-key indexes while it inserts the row, and checks
foreign keys afterwards, so the unique constraint wins. A first version of the
G2 test used exactly this row and was stopped by the wrong constraint; the G2
test therefore uses a district that K07 does not cover yet, so that only the
foreign key can reject it.

`zc_key2_unique` is declared because Part C requires every candidate key to be
`UNIQUE`. In this design it never fires on its own: a repeated
`(district, courier_id)` with a valid FK implies the same branch, so the primary
key `(district, branch_code)` is repeated too. It only fires first when the row
breaks the FK as well, as in the last test.

The `UNIQUE (courier_id, branch_code)` on `courier` looks redundant, because
`courier_id` is already the primary key. It is needed because PostgreSQL only
accepts a foreign key that references columns with a primary key or unique
constraint on exactly those columns.
