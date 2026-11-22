-- G2.1 Lost update on a wallet: session A (the customer's phone app).
--
-- Two payments from the same wallet at the same moment: A pays 300 TRY from
-- the phone, B pays 400 TRY through the call centre. The wallet holds 500 TRY,
-- so only one of them can succeed.
--
-- Run this file and g2_1_session_b.sql in two terminals, one step at a time,
-- in the order of the step numbers (A1, B2, A3, ...):
--   psql -X -d cmpe351_food
--   then paste each step.
-- The timeline with the real output is in docs/concurrency.md.
--
-- A test customer is created in step A1 and deleted in the last step, so the
-- sample data is left as it was. The experiment changes only
-- customer.wallet_balance; the wallet ledger and the payment rows are left
-- out to keep the timeline short.

-- Step A1 ---------------------------------------------------------------------
SET search_path = food;
INSERT INTO customer (full_name, phone, email, wallet_balance)
VALUES ('G2 Test Customer', '0500 000 00 01', 'g2.test@example.com', 500)
RETURNING customer_id AS cid \gset
\echo [A1] test customer :cid created with 500.00 in the wallet

-- =============================================================================
-- Part 1: the lost update (READ COMMITTED, the default)
-- The application reads the balance, checks it, and writes back old - amount.
-- =============================================================================

-- Step A3 ---------------------------------------------------------------------
BEGIN;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid \gset
\echo [A3] A reads balance :bal

-- Step A5 ---------------------------------------------------------------------
SELECT :bal >= 300 AS ok \gset
\if :ok
  UPDATE customer SET wallet_balance = :bal - 300 WHERE customer_id = :cid;
  \echo [A5] A: check passed, balance set to :bal - 300
\else
  \echo [A5] A: insufficient balance
\endif

-- Step A7 ---------------------------------------------------------------------
COMMIT;
\echo [A7] A committed

-- =============================================================================
-- Part 2: fix 1, SELECT ... FOR UPDATE
-- The read locks the row, so B's read waits until A has finished.
-- =============================================================================

-- Step A9 ---------------------------------------------------------------------
UPDATE customer SET wallet_balance = 500 WHERE customer_id = :cid;
BEGIN;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid FOR UPDATE \gset
\echo [A9] balance reset to 500.00; A reads :bal and locks the row

-- Step A11 --------------------------------------------------------------------
SELECT :bal >= 300 AS ok \gset
\if :ok
  UPDATE customer SET wallet_balance = :bal - 300 WHERE customer_id = :cid;
  \echo [A11] A: check passed, balance set to :bal - 300
\else
  \echo [A11] A: insufficient balance
\endif
COMMIT;
\echo [A11] A committed

-- =============================================================================
-- Part 3: fix 2, one atomic UPDATE ... WHERE that checks the condition
-- The check and the write are one statement, so there is no gap between them.
-- =============================================================================

-- Step A13 --------------------------------------------------------------------
UPDATE customer SET wallet_balance = 500 WHERE customer_id = :cid;
BEGIN;
UPDATE customer
   SET wallet_balance = wallet_balance - 300
 WHERE customer_id = :cid
   AND wallet_balance >= 300;
\echo [A13] balance reset to 500.00; conditional update of A changed :ROW_COUNT row(s)

-- Step A15 --------------------------------------------------------------------
COMMIT;
\echo [A15] A committed

-- Step A17 --------------------------------------------------------------------
DELETE FROM customer WHERE customer_id = :cid;
\echo [A17] test customer deleted
