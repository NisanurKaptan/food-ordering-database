-- G2.2 Repeatable read: session B. See g2_2_session_a.sql.

-- Step B2 ---------------------------------------------------------------------
SET search_path = food;
\set ON_ERROR_STOP off
SELECT customer_id AS cid FROM customer WHERE phone = '0500 000 00 02' \gset
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid \gset
\echo [B2] B (REPEATABLE READ) reads balance :bal

-- Step B4 ---------------------------------------------------------------------
SELECT :bal >= 400 AS ok \gset
\echo [B4] B: check 400 <= :bal passes on its snapshot

-- Step B6 ---------------------------------------------------------------------
-- A holds the row lock from its UPDATE, so this statement WAITS until A ends.
-- A commits a change to this row, and B's snapshot is older than that change:
-- under REPEATABLE READ, B may not overwrite it, and gets a serialization error.
UPDATE customer SET wallet_balance = :bal - 400 WHERE customer_id = :cid;
\echo [B6] B: UPDATE finished (see the line above: error or UPDATE 1)

-- Step B8 ---------------------------------------------------------------------
-- The transaction is aborted; it can only be rolled back.
ROLLBACK;
\echo [B8] B rolled back; the application retries the whole payment

-- Step B9 ---------------------------------------------------------------------
-- The retry is a new transaction with a new snapshot: it sees A's payment.
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid \gset
SELECT :bal >= 400 AS ok \gset
\if :ok
  UPDATE customer SET wallet_balance = :bal - 400 WHERE customer_id = :cid;
  \echo [B9] retry: balance :bal, check passed
\else
  \echo [B9] retry: balance :bal is less than 400, payment rejected
\endif
COMMIT;
SELECT wallet_balance AS final_balance FROM customer WHERE customer_id = :cid \gset
\echo [B9] final balance :final_balance
