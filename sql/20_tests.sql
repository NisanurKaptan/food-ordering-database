-- Business-rule tests: each prints PASS when the database rejects the change. Runs in a rolled-back transaction.
--   Views (Part F)                                       [done]
--   BR1-BR12                                             [Final]
--
-- Run: psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f sql/20_tests.sql
-- A test that fails raises an exception, so ON_ERROR_STOP ends the script there.

SET search_path = food;
SET client_min_messages = notice;

BEGIN;

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

-- Valid operation: a planned batch can be edited through the plan board.
DO $$
DECLARE
  v_id integer;
  v_n  integer;
BEGIN
  SELECT min(batch_id) INTO v_id FROM v_planned_prep_batches;
  UPDATE v_planned_prep_batches SET batches = batches + 1 WHERE batch_id = v_id;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'FAIL view: update of planned batch % changed % rows', v_id, v_n;
  END IF;
  RAISE NOTICE 'PASS view: planned batch % edited through v_planned_prep_batches', v_id;
END $$;

-- WITH CHECK OPTION: an update that would move the row out of the view is rejected.
DO $$
DECLARE
  v_id integer;
BEGIN
  SELECT min(batch_id) INTO v_id FROM v_planned_prep_batches;
  UPDATE v_planned_prep_batches SET status = 'CANCELLED' WHERE batch_id = v_id;
  RAISE EXCEPTION 'FAIL view: batch % left v_planned_prep_batches through an update', v_id;
EXCEPTION WHEN with_check_option_violation THEN
  RAISE NOTICE 'PASS view: update rejected: %', SQLERRM;
END $$;

-- WITH CHECK OPTION: an insert of a row the view would not show is rejected.
DO $$
BEGIN
  INSERT INTO v_planned_prep_batches (branch_id, ingredient_id, batches, status, planned_at)
  SELECT 1, ingredient_id, 1, 'CANCELLED', timestamptz '2026-12-31 20:00+03'
    FROM ingredient WHERE batch_yield IS NOT NULL ORDER BY ingredient_id LIMIT 1;
  RAISE EXCEPTION 'FAIL view: a CANCELLED batch was inserted through v_planned_prep_batches';
EXCEPTION WHEN with_check_option_violation THEN
  RAISE NOTICE 'PASS view: insert rejected: %', SQLERRM;
END $$;

-- v_open_orders: with the clock fixed at the end of the sample data, no open
-- order has a negative age.
SET LOCAL food.as_of = '2026-12-31 22:30+03';
DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_bad FROM v_open_orders WHERE age_minutes < 0;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'FAIL view: % open orders have a negative age', v_bad;
  END IF;
  RAISE NOTICE 'PASS view: v_open_orders ages are all >= 0 at food.as_of';
END $$;

-- v_customer_directory shows no e-mail and only the last four phone digits.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'food' AND table_name = 'v_customer_directory'
                AND column_name IN ('email', 'phone')) THEN
    RAISE EXCEPTION 'FAIL view: v_customer_directory exposes email or phone';
  END IF;
  IF EXISTS (SELECT 1 FROM v_customer_directory WHERE phone_masked !~ '^\*{6}[0-9]{4}$') THEN
    RAISE EXCEPTION 'FAIL view: a masked phone shows more than four digits';
  END IF;
  RAISE NOTICE 'PASS view: v_customer_directory hides email and masks phone';
END $$;

ROLLBACK;
