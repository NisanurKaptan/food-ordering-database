# Demo video script (max 8 minutes)

The assignment asks the video to show five things:

1. `build.sh` on an empty database
2. the tests
3. two procedures
4. one concurrency experiment
5. one denied permission

The plan below shows all five in about 7 minutes, in one terminal. The command
durations were measured on this machine, and the outputs quoted are from a
real run.

| Time | Part | Assignment item |
| --- | --- | --- |
| 0:00–0:30 | Introduction | — |
| 0:30–1:30 | Build from an empty database | 1 |
| 1:30–2:30 | Tests | 2 |
| 2:30–4:30 | `place_order` as the order clerk, with denied permissions | 3, 5 |
| 4:30–5:45 | `complete_prep_batch` as the kitchen clerk | 3, 5 |
| 5:45–7:15 | Concurrency G2.3: deadlock and its fix | 4 |
| 7:15–7:40 | Closing | — |

## Before recording

- Terminal font about 16–18 pt, window about 120 columns wide. Turn notifications off.
- `cd ~/Desktop/cmpe351-project03`
- Run the whole flow once as a rehearsal. Then run `./build.sh` once more,
  so the recording starts from clean data. The demos commit real rows.
- Record with macOS **Cmd + Shift + 5** (record the terminal window). Upload to
  YouTube as **Unlisted**, or share a Google Drive link with "anyone with the link".
- `clear` before every part. Read your narration as you speak, but do not read
  the screen aloud.

---

## 0:00–0:30 Introduction

Screen:

```bash
ls
```

Say:

> Hi, I am Nisanur Kaptan. This is my CMPE 351 Project 03, scenario S3: the
> food-ordering database of Lezzet Durağı, a restaurant chain with four branches.
> Everything is in PostgreSQL 17, schema `food`. The `sql` folder holds the
> schema, functions, triggers, views, security and seed; `concurrency` holds the
> experiments; `docs` holds the report.

## 0:30–1:30 Build from an empty database

```bash
dropdb cmpe351_food
```
```bash
./build.sh
```
```bash
psql -X -d cmpe351_food -c "SELECT count(*) AS tables FROM pg_tables WHERE schemaname = 'food'"
```

Expected output: 8 lines starting with `>> sql/...`, then
`Build finished in 12 s`, then `tables = 28`.

Say:

> I drop the database, so the build really starts from nothing. `build.sh` runs
> the files in order: reset, schema, functions, triggers, views, roles, seed
> data and indexes. The seed checks itself: every stock balance must equal the
> sum of its ledger rows, otherwise the build stops. It finishes in about
> 12 seconds, and we have 28 tables.

## 1:30–2:30 Tests

```bash
psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/20_tests.sql 2>&1 | grep -E "PASS|FAIL"
```
```bash
psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/21_security_tests.sql 2>&1 | grep -E "PASS|FAIL" | tail -12
```

Expected output: 36 PASS lines, then the last 12 of 26 PASS lines. There are no
FAIL lines.

Say (scroll slowly):

> `20_tests` tries to break every business rule, BR1 to BR11: negative stock,
> placing an order without stock, a wrong status change, overpaying, and so on.
> PASS means the database refused. It also shows that two procedures leave
> nothing behind when they fail halfway. `21_security_tests` switches to each
> role with `SET ROLE` and shows one allowed and one denied action per role,
> 26 checks. The tests run in transactions that roll back, so they can run again.

## 2:30–4:30 Procedure 1: `place_order`, as the order clerk

```bash
psql -X -d cmpe351_food -U demo_order_clerk -f demo/demo_1_order_clerk.sql
```

The output comes all at once. Scroll up and talk through it one block at a time.

Say:

> I log in as `demo_order_clerk`, a real login in the `order_clerk` role.
>
> **Block 1.** The clerk creates a cart with 2 Kıymalı Pide. The clerk does not
> type a price: a trigger copies the menu price, 300 TRY, and another trigger
> computes the subtotal, 600.
>
> **Block 2.** `place_order` checks the cart, takes the delivery fee from the
> branch's zone, and reserves every ingredient. Before, BEEF-MINCE had 0
> reserved; after, it has 0.240 kg, and PIDE-DOUGH 0.500. The total is
> 756 TRY: (600 + 30 fee) × 1.20 VAT.
>
> **Block 3.** The reservation is one statement per ingredient:
> `UPDATE … SET reserved = reserved + need WHERE available >= need`. Checking
> and writing in one statement means two clerks cannot both take the last
> portion. A cart for 500 pides fails with "insufficient stock for ingredient
> BEEF-MINCE … need 60 kg, available 12.373 kg". The order stays in CART, and
> the reserved amounts did not change. The procedure is all or nothing.
>
> **Block 4, denied permissions.** The order clerk may not read phone numbers:
> `permission denied for table customer`. Only support agents and the admin can
> (BR12). The clerk sees a masked phone through `v_customer_directory`.
> The clerk also cannot set a status by hand: `permission denied for table
> customer_order`. Status changes only through the procedures, so nobody can skip
> the stock check.

## 4:30–5:45 Procedure 2: `complete_prep_batch`, as the kitchen clerk

```bash
psql -X -d cmpe351_food -U demo_kitchen_clerk -f demo/demo_2_kitchen_clerk.sql
```

Say:

> Now I am `demo_kitchen_clerk`. The kitchen plans a batch of köfte mix through
> its plan-board view; the view has `WITH CHECK OPTION`, so it can only create
> PLANNED batches. One batch needs seven components, for example 4 kg of beef.
>
> `complete_prep_batch` writes one ledger row per component and one for the
> mix, in one transaction: beef goes from 11.429 to 7.429, and KOFTE-MIX goes up
> by 5 kg. If any component were short, all rows would be rolled back (BR7);
> that is tested in `20_tests`.
>
> The kitchen clerk cannot write the stock ledger directly: `permission denied
> for table stock_movement`. Stock changes only through the procedures.

## 5:45–7:15 Concurrency: G2.3 deadlock

```bash
concurrency/run_two_sessions.sh concurrency/g2_3_session_a.sql concurrency/g2_3_session_b.sql
```

It runs about 20 s. Talk while it runs, then point at the lines.

Say:

> This runner plays two psql sessions, A and B, one step every 1.5 seconds,
> and timestamps every line. Two orders at the same branch both need beef and
> pide dough.
>
> **Part 1.** A naive reservation follows the order lines: A locks the beef
> first, B locks the dough first. Then each waits for the other: a cycle. After
> one second, `deadlock_timeout`, PostgreSQL finds it and aborts B: `deadlock
> detected`. A continues, and B's half-done work is rolled back.
>
> **Part 2.** The fix is in `place_order`: it always locks ingredients in
> `ingredient_id` order. Now both lock the beef first, so B simply waits about
> 1.5 seconds and then places its order. No deadlock and no error. Both parts
> roll back, so the data is unchanged.

## 7:15–7:40 Closing

Say:

> All four concurrency experiments, the EXPLAIN analysis, the privilege matrix
> and the design decisions are in `docs/REPORT.pdf`. Thank you.

---

## If something goes wrong while recording

- **`dropdb` says the database is being accessed:** a psql window is still open
  on it. Close it and try again.
- **psql opens a pager (`:` at the bottom):** press `q`. The demo scripts turn
  the pager off, but a plain `psql -c` can still open one.
- **Demo 1 shows other numbers:** an earlier demo run already reserved stock.
  Run `./build.sh` and start again.
