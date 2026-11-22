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
later than the step that sent it. The outputs below are copied from such a run
on PostgreSQL 17.

## Results

| # | Case | Isolation | A pays | B pays | Final balance | Outcome |
| --- | --- | --- | --- | --- | --- | --- |
| 1a | Read, check, write back `old − amount` | READ COMMITTED | 300 ✔ | 400 ✔ | 100.00 | **Lost update**: 700 paid from a 500 wallet |
| 1b | Fix 1: `SELECT … FOR UPDATE` | READ COMMITTED | 300 ✔ | rejected | 200.00 | Correct: B waits, then reads 200.00 |
| 1c | Fix 2: `UPDATE … WHERE wallet_balance >= amount` | READ COMMITTED | 300 ✔ | rejected | 200.00 | Correct: B's update changes 0 rows |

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
| 1.6 s | | `BEGIN; SELECT wallet_balance` → **500.00** |
| 3.1 s | `BEGIN; SELECT wallet_balance` → **500.00** | |
| 4.6 s | | check `500.00 >= 400` → passes |
| 6.1 s | check `500.00 >= 300` → passes; `UPDATE … SET wallet_balance = 200.00` → `UPDATE 1` (row locked) | |
| 7.6 s | | `UPDATE … SET wallet_balance = 100.00` → **waits** for A's row lock |
| 9.1 s | `COMMIT` | `UPDATE 1` (the lock is free) |
| 10.6 s | | `COMMIT`; balance = **100.00** |

Both checks passed on the same stale 500.00, and B's write overwrote A's:
A's payment is lost from the balance. 700 TRY were paid from a 500 TRY wallet,
yet the balance is positive, so the `CHECK (VALUE >= 0)` on the `amount_try`
domain does not notice anything. The check protects one row version; it cannot
see that the value was computed from an old one.

Why the row lock did not help: B waited at its `UPDATE`, but the new value
(`100.00`) was already computed in B's application from the read at 1.6 s.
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
| 18.2 s | | `BEGIN`; conditional `UPDATE` (−400) → **waits** |
| 19.7 s | `COMMIT` | `UPDATE 0`; the application sees 0 rows → `ROLLBACK`, payment rejected |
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
