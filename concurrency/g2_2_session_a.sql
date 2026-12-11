-- G2.2 Repeatable read: experiment G2.1 under REPEATABLE READ, session A.
--
-- The same two wallet payments as in G2.1 (A: 300 TRY from the phone,
-- B: 400 TRY through the call centre, wallet 500 TRY), with the same
-- read-check-write code. Only the isolation level changes.
--
-- Run: concurrency/run_two_sessions.sh concurrency/g2_2_session_a.sql concurrency/g2_2_session_b.sql
-- or by hand in two terminals, steps in number order (A1, B2, A3, ...).
-- A test customer is created in step A1 and deleted in the last step.

-- Step A1 ---------------------------------------------------------------------
SET search_path = food;
INSERT INTO customer (full_name, phone, email, wallet_balance)
VALUES ('G2 Test Customer', '0500 000 00 02', 'g2.2.test@example.com', 500)
RETURNING customer_id AS cid \gset
\echo [A1] test customer :cid created with 500.00 in the wallet

-- Step A3 ---------------------------------------------------------------------
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT wallet_balance AS bal FROM customer WHERE customer_id = :cid \gset
\echo [A3] A (REPEATABLE READ) reads balance :bal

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

-- Step A11 --------------------------------------------------------------------
DELETE FROM customer WHERE customer_id = :cid;
\echo [A11] test customer deleted
