-- G2.1 Lost update on a wallet: session B (the call centre).
-- See g2_1_session_a.sql for the story and how to run the steps.

-- Step B2 ---------------------------------------------------------------------
SET search_path = food;
SELECT customer_id AS cid FROM customer WHERE phone = '0500 000 00 01' \gset

-- =============================================================================
-- Part 1: the lost update (READ COMMITTED)
-- =============================================================================
BEGIN;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid \gset
\echo [B2] B reads balance :bal

-- Step B4 ---------------------------------------------------------------------
-- Not shown in the plain timeline: A has not written yet, so B's check also
-- passes on the same 500.00.
SELECT :bal >= 400 AS ok \gset

-- Step B6 ---------------------------------------------------------------------
-- A holds the row lock from its UPDATE, so this statement WAITS until A ends.
\if :ok
  UPDATE customer SET wallet_balance = :bal - 400 WHERE customer_id = :cid;
  \echo [B6] B: check passed, balance set to :bal - 400
\else
  \echo [B6] B: insufficient balance
\endif

-- Step B8 ---------------------------------------------------------------------
COMMIT;
SELECT wallet_balance AS final_balance FROM customer WHERE customer_id = :cid \gset
\echo [B8] B committed; final balance :final_balance after paying 300 + 400 from 500

-- =============================================================================
-- Part 2: fix 1, SELECT ... FOR UPDATE
-- =============================================================================

-- Step B10 --------------------------------------------------------------------
-- A holds the row lock, so this SELECT ... FOR UPDATE WAITS until A ends,
-- and then reads the balance A committed.
BEGIN;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid FOR UPDATE \gset
\echo [B10] B reads :bal and locks the row
SELECT :bal >= 400 AS ok \gset
\if :ok
  UPDATE customer SET wallet_balance = :bal - 400 WHERE customer_id = :cid;
  \echo [B10] B: check passed, balance set to :bal - 400
  COMMIT;
\else
  \echo [B10] B: insufficient balance, payment rejected
  ROLLBACK;
\endif
SELECT wallet_balance AS final_balance FROM customer WHERE customer_id = :cid \gset
\echo [B10] final balance :final_balance

-- =============================================================================
-- Part 3: fix 2, one atomic UPDATE ... WHERE
-- =============================================================================

-- Step B14 --------------------------------------------------------------------
-- A holds the row lock, so this UPDATE WAITS. When A commits, READ COMMITTED
-- re-checks the WHERE clause on the new row version (200.00 >= 400 is false),
-- so the UPDATE changes 0 rows.
BEGIN;
UPDATE customer
   SET wallet_balance = wallet_balance - 400
 WHERE customer_id = :cid
   AND wallet_balance >= 400;
SELECT :ROW_COUNT = 1 AS ok \gset
\if :ok
  \echo [B14] B: payment done
  COMMIT;
\else
  \echo [B14] B: conditional update changed 0 rows, payment rejected
  ROLLBACK;
\endif

-- Step B16 --------------------------------------------------------------------
SELECT wallet_balance AS final_balance FROM customer WHERE customer_id = :cid \gset
\echo [B16] final balance :final_balance
