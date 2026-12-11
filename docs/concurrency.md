# Concurrency experiments (Part G2)

Each experiment runs in two `psql` sessions. The session scripts are in
`concurrency/`; every step is marked `-- Step A1`, `-- Step B2`, ... and the
steps run in number order. They can be run by hand in two terminals, or
automatically:

```bash
concurrency/run_two_sessions.sh concurrency/g2_1_session_a.sql concurrency/g2_1_session_b.sql
```

The runner sends one step every 1.5 s and prints every output line with the
time since the start. A statement that waits for a lock therefore shows up
later than the step that sent it. The timelines below are taken from such runs
on PostgreSQL 17; the complete output of each run is in `docs/concurrency_runs/`.

| Experiment | Files | Runs in |
| --- | --- | --- |
| G2.1 lost update | `g2_1_session_a.sql`, `g2_1_session_b.sql` | `cmpe351_food`; cleans up after itself |
| G2.2 repeatable read | `g2_2_session_a.sql`, `g2_2_session_b.sql` | `cmpe351_food`; cleans up after itself |
| G2.3 deadlock | `g2_3_session_a.sql`, `g2_3_session_b.sql` | `cmpe351_food`; both parts roll back, test orders are deleted |
| G2.4 write skew | `g2_4_session_a.sql`, `g2_4_session_b.sql` | a copy, see below: it commits dispatches that cannot be undone |

G2.4 commits orders and stock movements, and the stock ledger is append-only.
It therefore runs in a throw-away copy of the database:

```bash
createdb -T cmpe351_food cmpe351_food_g2
concurrency/run_two_sessions.sh concurrency/g2_4_session_a.sql concurrency/g2_4_session_b.sql cmpe351_food_g2
dropdb cmpe351_food_g2
```

## Results

| # | Case | Isolation | A pays | B pays | Final balance | Outcome |
| --- | --- | --- | --- | --- | --- | --- |
| 1a | Read, check, write back `old − amount` | READ COMMITTED | 300 ✔ | 400 ✔ | 100.00 | **Lost update**: 700 paid from a 500 wallet |
| 1b | Fix 1: `SELECT … FOR UPDATE` | READ COMMITTED | 300 ✔ | rejected | 200.00 | Correct: B waits, then reads 200.00 |
| 1c | Fix 2: `UPDATE … WHERE wallet_balance >= amount` | READ COMMITTED | 300 ✔ | rejected | 200.00 | Correct: B's update changes 0 rows |
| 2 | Read, check, write back (as 1a) | REPEATABLE READ | 300 ✔ | serialization error, retry rejected | 200.00 | Correct: B may not overwrite a change made after its snapshot |

| # | Case | Outcome |
| --- | --- | --- |
| 3a | Two orders reserve BEEF-MINCE and PIDE-DOUGH in opposite order | `deadlock detected`: B is aborted after `deadlock_timeout` (1 s), A goes on |
| 3b | Both through `place_order` (ingredient_id order) | B waits for A's locks, then succeeds: no deadlock |
| 4a | Two dispatchers, courier carries 2, READ COMMITTED | both succeed: **courier carries 4** (BR5 broken) |
| 4b | Same, SERIALIZABLE | A commits, B's `COMMIT` fails: `could not serialize access due to read/write dependencies` |
| 4c | Same, REPEATABLE READ | both succeed: **courier carries 4** |
| 4d | Both through `dispatch_order` (READ COMMITTED, courier row locked) | B waits, then counts 3 and is rejected |

## G2.1 Lost update: two payments from the same wallet

The customer pays 300 TRY in the phone app (session A) while the call centre
takes a 400 TRY wallet payment for the same customer (session B). The wallet
holds 500 TRY, so only one payment may succeed. A test customer is created at
the start and deleted at the end; only `customer.wallet_balance` is changed.

### 1a. The anomaly (READ COMMITTED)

The application reads the balance, checks `balance >= amount` itself, and
writes back the value it computed.

| Time | Session A (phone) | Session B (call centre) |
| --- | --- | --- |
| 1.5 s | | `BEGIN; SELECT wallet_balance` → **500.00** |
| 3.1 s | `BEGIN; SELECT wallet_balance` → **500.00** | |
| 4.6 s | | check `500.00 >= 400` → passes |
| 6.1 s | check `500.00 >= 300` → passes; `UPDATE … SET wallet_balance = 200.00` → `UPDATE 1` (row locked) | |
| 7.6 s | | `UPDATE … SET wallet_balance = 100.00` → **waits** for A's row lock |
| 9.1 s | `COMMIT` | `UPDATE 1` (the lock is free) |
| 10.7 s | | `COMMIT`; balance = **100.00** |

Both checks passed on the same stale 500.00, and B's write overwrote A's:
A's payment is lost from the balance. 700 TRY were paid from a 500 TRY wallet,
yet the balance is positive, so the `CHECK (VALUE >= 0)` on the `amount_try`
domain does not notice anything. The check protects one row version; it cannot
see that the value was computed from an old one.

Why the row lock did not help: B waited at its `UPDATE`, but the new value
(`100.00`) was already computed in B's application from the read at 1.5 s.
After the wait, READ COMMITTED re-reads the row only to re-check the `WHERE`
clause (`customer_id = …`, still true); a constant in `SET` is not recomputed.

### 1b. Fix 1: lock the row when reading (`SELECT … FOR UPDATE`)

| Time | Session A | Session B |
| --- | --- | --- |
| 12.2 s | balance reset to 500.00; `BEGIN; SELECT wallet_balance … FOR UPDATE` → 500.00 (row locked) | |
| 13.7 s | | `BEGIN; SELECT wallet_balance … FOR UPDATE` → **waits** |
| 15.2 s | check passes; `UPDATE` → 200.00; `COMMIT` | reads **200.00**; check `200.00 >= 400` fails → `ROLLBACK`, payment rejected |

The read itself takes the lock, so B cannot read until A has finished. The
check, the computation and the write all happen while the lock is held.

### 1c. Fix 2: one atomic conditional `UPDATE`

```sql
UPDATE customer
   SET wallet_balance = wallet_balance - 400
 WHERE customer_id = :cid
   AND wallet_balance >= 400;
```

| Time | Session A | Session B |
| --- | --- | --- |
| 16.7 s | balance reset to 500.00; `BEGIN`; conditional `UPDATE` (−300) → `UPDATE 1` (row locked) | |
| 18.3 s | | `BEGIN`; conditional `UPDATE` (−400) → **waits** |
| 19.8 s | `COMMIT` | `UPDATE 0`; the application sees 0 rows → `ROLLBACK`, payment rejected |
| 21.3 s | | balance = **200.00** |

There is no gap between check and write: both are the same statement, and the
new value is computed from the row as it is when the lock is granted. After A
commits, READ COMMITTED re-evaluates the `WHERE` clause on the new row version
(`200.00 >= 400` is false), so B changes nothing. The application must look
at the row count: 0 rows means "not enough money".

### ACID and isolation

- **I (isolation)**: the anomaly is an isolation failure. Each transaction
  alone is correct; only their interleaving loses an update.
- **C (consistency)**: the business rule "a wallet never pays more than it
  holds" is broken although every constraint holds.
- READ COMMITTED does not prevent a lost update made by read–compute–write in
  the application. REPEATABLE READ and SERIALIZABLE do: the second writer gets
  `could not serialize access due to concurrent update` (experiment G2.2).
  Under READ COMMITTED, the fixes are explicit row locks (1b) or doing the
  check and the write in one statement (1c).

## G2.2 Repeatable read: the same two payments

The code of G2.1 part 1a, unchanged; both transactions start with
`BEGIN ISOLATION LEVEL REPEATABLE READ`.

| Time | Session A (phone) | Session B (call centre) |
| --- | --- | --- |
| 1.6 s | | `BEGIN … REPEATABLE READ; SELECT wallet_balance` → **500.00** |
| 3.1 s | `BEGIN … REPEATABLE READ; SELECT wallet_balance` → **500.00** | |
| 4.6 s | | check `500.00 >= 400` → passes |
| 6.1 s | check passes; `UPDATE … = 200.00` → `UPDATE 1` (row locked) | |
| 7.6 s | | `UPDATE … = 100.00` → **waits** for A's row lock |
| 9.2 s | `COMMIT` | `ERROR: could not serialize access due to concurrent update` |
| 10.7 s | | `ROLLBACK`; the application retries the payment |
| 12.2 s | | new transaction reads **200.00**; `200.00 >= 400` fails → payment rejected; balance stays **200.00** |

**Why the error.** A REPEATABLE READ transaction works on one snapshot, taken
at its first statement. B's snapshot shows the balance as 500.00. When A's
lock is released, the row B wants to update has a newer version, written by a
transaction that committed *after* B's snapshot. Under READ COMMITTED B would
simply update that newer version (and lose A's payment, as in 1a). Under
REPEATABLE READ it may not: B would then be writing over a value it has never
seen, which is exactly a lost update. PostgreSQL aborts B instead
(SQLSTATE `40001`).

**What the application must do.** A serialization failure is not a bug report
but a "try again": roll back and run the whole transaction again, reads
included. The retry has a fresh snapshot, sees 200.00, and rejects the
400 TRY payment. Without the retry loop the customer just gets an error.

**Compared with the fixes of G2.1.** `FOR UPDATE` (1b) and the conditional
`UPDATE` (1c) make B wait and then decide on the current value, with no error
and no retry. REPEATABLE READ detects the conflict instead of preventing it;
it costs a retry, but protects every read-modify-write in the transaction,
including ones the programmer forgot to lock.

## G2.3 Deadlock: two orders of the same branch

Two CART orders at KDK both need BEEF-MINCE (ingredient 5) and PIDE-DOUGH
(ingredient 59). The scenario's example uses mozzarella and flour; the menu
of this project has neither, so the two pide ingredients take their place.

### 3a. Reservation in line order: deadlock

A naive `place_order` reserves the ingredients in the order of the order's
lines. A's order needs the beef first, B's order the dough first.

| Time | Session A | Session B |
| --- | --- | --- |
| 3.1 s | `BEGIN`; reserve BEEF-MINCE → `UPDATE 1` (row locked) | |
| 4.6 s | | `BEGIN`; reserve PIDE-DOUGH → `UPDATE 1` (row locked) |
| 6.1 s | reserve PIDE-DOUGH → **waits** for B | |
| 7.7 s | | reserve BEEF-MINCE → **waits** for A: a cycle |
| 8.8 s | `UPDATE 1` (B's locks are gone) | `ERROR: deadlock detected` — `Process 17019 waits for ShareLock on transaction 72832; blocked by process 17018. Process 17018 waits for ShareLock on transaction 72833; blocked by process 17019.` |
| 9.2 s | `ROLLBACK` (the experiment keeps nothing) | |
| 10.7 s | | `ROLLBACK` |

A waits for B and B waits for A: neither can ever go on. PostgreSQL does not
look for cycles on every lock wait, which would be expensive; a session that
has waited `deadlock_timeout` (1 s by default) runs the check. A started
waiting at 6.1 s and checked at about 7.1 s, before B waited, and found no
cycle. B started waiting at 7.7 s, checked at 8.8 s, found the cycle, and was
aborted. Its locks were released, so A's waiting `UPDATE` went through.

### 3b. The fix: one lock order for everybody

`place_order` reserves in `ingredient_id` order, whatever the order of the
lines. Every transaction that needs both rows locks BEEF-MINCE (5) before
PIDE-DOUGH (59), so a cycle cannot form: whoever gets row 5 first also gets
row 59, and the other waits at row 5 while holding nothing.

| Time | Session A | Session B |
| --- | --- | --- |
| 12.2 s | `BEGIN; CALL place_order(5491)` → placed, locks held | |
| 13.8 s | | `BEGIN; CALL place_order(5492)` → **waits** at BEEF-MINCE |
| 15.3 s | `ROLLBACK` (locks released) | `place_order` goes on: order 5492 placed |
| 16.8 s | | `ROLLBACK` |

B now waits about 1.5 s, but no transaction is aborted. Both parts end with
`ROLLBACK`, and the two test CART orders are deleted afterwards, so the
experiment leaves the database as it was.

## G2.4 Write skew: two dispatchers, one courier (BR5)

A KDK courier already carries 2 orders. Two dispatchers each assign one more
order to them at the same moment. The dispatch is written out as an
application without the procedure would run it: count the courier's orders,
and if fewer than 3, update the order. The two orders are different rows
(and need no common ingredient, so no stock row links them either).
Each part uses its own courier and its own two orders.

### 4a. READ COMMITTED: the rule is broken

| Time | Session A | Session B |
| --- | --- | --- |
| 1.6 s | | `BEGIN`; count → **2** |
| 3.1 s | `BEGIN`; count → **2** | |
| 4.6 s | | `2 < 3`; `UPDATE` order 5496 → `UPDATE 1` |
| 6.1 s | `2 < 3`; `UPDATE` order 5495 → `UPDATE 1` (no wait: a different row) | |
| 7.7 s | | `COMMIT`; courier carries 3 |
| 9.2 s | `COMMIT` → courier carries **4** | |

This is a *write skew*: each transaction reads the same set (the courier's
orders), decides from it, and then writes a row the other one did not read
as changed. No row is written twice, so no lock is ever contended, and every
constraint holds row by row. The rule "at most 3" is about a *set* of rows,
and nothing protects the set.

### 4b. SERIALIZABLE: one transaction is aborted

| Time | Session A | Session B |
| --- | --- | --- |
| 10.7 s | | `BEGIN … SERIALIZABLE`; count → 2 |
| 12.2 s | `BEGIN … SERIALIZABLE`; count → 2 | |
| 13.8 s | | `UPDATE` order 5500 → `UPDATE 1` |
| 15.3 s | `UPDATE` order 5499 → `UPDATE 1` | |
| 16.8 s | `COMMIT` → succeeds | |
| 18.3 s | | `COMMIT` → `ERROR: could not serialize access due to read/write dependencies among transactions` — `Reason code: Canceled on identification as a pivot, during commit attempt.` Courier carries 3. |

SERIALIZABLE in PostgreSQL is *serializable snapshot isolation* (SSI). It
records what each transaction read (here: the courier's orders) and checks
whether another transaction wrote into it. A read the set that B then
changed, and B read the set that A changed: A → B and B → A. No serial order
of A and B can give this result, so the transaction that would close the cycle
at commit is aborted. It is safe to retry; the retry counts 3 and stops.

### 4c. REPEATABLE READ is not enough

| Time | Session A | Session B |
| --- | --- | --- |
| 19.9 s | `BEGIN … REPEATABLE READ`; count → 2 | |
| 21.4 s | | `BEGIN … REPEATABLE READ`; count → 2 |
| 22.9 s | `UPDATE` order 5502 → `UPDATE 1` | |
| 24.5 s | | `UPDATE` order 5503 → `UPDATE 1` |
| 26.0 s | `COMMIT` | |
| 27.5 s | | `COMMIT` → courier carries **4** |

REPEATABLE READ (snapshot isolation) stops a transaction from writing a
**row** that changed after its snapshot; that is what saved G2.2. Here no row
is written by both: A writes order 5502, B writes order 5503. Each reads a
consistent snapshot in which the courier has 2 orders, and each snapshot is
correct on its own. Snapshot isolation does not check reads against other
transactions' writes, so it cannot see that the two decisions together break
the rule. Only SERIALIZABLE tracks those read–write dependencies.

### 4d. The fix in `dispatch_order`: lock the courier

`dispatch_order` locks the courier's row (`SELECT … FROM courier … FOR UPDATE`)
before it counts. Every dispatch to the same courier needs this lock, so two
dispatches to one courier run one after the other; dispatches to different
couriers do not wait for each other.

| Time | Session A | Session B |
| --- | --- | --- |
| 29.0 s | `BEGIN; CALL dispatch_order(5505, 9)` → courier now carries 3; courier row locked | |
| 30.6 s | | `BEGIN; CALL dispatch_order(5506, 9)` → **waits** for the courier row |
| 32.1 s | `COMMIT` | `ERROR: courier 9 (Tolga Kara) already carries 3 orders (at most 3)` |

After the wait, B's count runs with a new snapshot (READ COMMITTED takes one
per statement), sees A's committed dispatch, and stops. The lock turns the
set rule into a row conflict: both transactions now contend for the same
row, which the database can serialize. This works under READ COMMITTED only:
under REPEATABLE READ, B's count after the wait would still use its old
snapshot and see 2.

## ACID and isolation levels

| Experiment | Anomaly | ACID property | Lowest level that prevents it | Fix used in the project |
| --- | --- | --- | --- | --- |
| G2.1 | lost update (read–compute–write) | I; C broken as a result | REPEATABLE READ | `FOR UPDATE` or conditional `UPDATE` (READ COMMITTED) |
| G2.2 | (G2.1 prevented) | I | REPEATABLE READ: aborts the second writer | retry on SQLSTATE `40001` |
| G2.3 | deadlock | I (locking for isolation); A: the aborted transaction is rolled back completely | none: deadlocks happen at every level | one global lock order (`ingredient_id`) |
| G2.4 | write skew | I; C (BR5) broken | SERIALIZABLE only | lock the courier row before counting (`dispatch_order`) |

- **A (atomicity)** shows in G2.3: the deadlock victim's first reservation is
  undone together with the rest of its transaction; nothing half-done stays.
- **C (consistency)** is what the anomalies break: in G2.1 and G2.4 every
  constraint holds row by row, but a business rule over several rows or
  versions (wallet pays at most its balance; courier carries at most 3) does
  not.
- **I (isolation)** is the subject of all four: each transaction alone is
  correct; only their interleaving is not.
- **D (durability)** is not tested by these experiments: what `COMMIT`
  returned stays, whatever happens later.
