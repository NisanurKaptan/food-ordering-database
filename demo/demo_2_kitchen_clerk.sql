-- Demo 2 (video): the kitchen completes a prep batch, as the login demo_kitchen_clerk.
--   psql -X -d cmpe351_food -U demo_kitchen_clerk -f demo/demo_2_kitchen_clerk.sql
--
-- Shows: procedure complete_prep_batch (BR7): one batch of KOFTE-MIX at BJK
-- uses its 7 components and produces the mix, all in one transaction.

\set ON_ERROR_STOP off
SET search_path = food;
\pset footer off
\pset pager off
-- When run by demo/run_demo.sh (psql -v demo_pause=1), stop after each block
-- so the viewer can read it: wait for Enter, or with -v demo_sleep=N sleep N
-- seconds (run_demo.sh --auto). Run alone, the script does not stop.
\if :{?demo_pause}
\else
  \set demo_pause 0
\endif
SELECT current_user AS logged_in_as;

\echo
\echo '=== 1. Plan a batch on the kitchen plan board (updatable view) ===================='
INSERT INTO v_planned_prep_batches (branch_id, ingredient_id, batches, status, planned_at)
SELECT 2, ingredient_id, 1, 'PLANNED', now() FROM ingredient WHERE code = 'KOFTE-MIX'
RETURNING batch_id AS b \gset
SELECT batch_id, branch_id, batches, status FROM prep_batch WHERE batch_id = :b;

\echo '--- the recipe of one batch, and the stock at BJK before'
SELECT c.code AS component, p.quantity_per_batch AS needs, s.on_hand
  FROM prep_recipe_line p
  JOIN ingredient c ON c.ingredient_id = p.component_id
  JOIN v_stock_status s ON s.branch_id = 2 AND s.ingredient_id = p.component_id
 WHERE p.prepared_id = (SELECT ingredient_id FROM ingredient WHERE code = 'KOFTE-MIX')
 ORDER BY c.code;
SELECT ingredient_code, on_hand FROM v_stock_status WHERE branch_id = 2 AND ingredient_code = 'KOFTE-MIX';

\if :demo_pause
  \if :{?demo_sleep}
    SELECT pg_sleep(:demo_sleep) \g /dev/null
  \else
    \prompt '                                              [Enter: next step] ' dummy
  \endif
\endif
\echo
\echo '=== 2. CALL complete_prep_batch ===================================================='
CALL complete_prep_batch(:b);
SELECT batch_id, status, completed_at::time(0) FROM prep_batch WHERE batch_id = :b;
\echo '--- every component went down, the mix went up'
SELECT c.code AS component, s.on_hand
  FROM prep_recipe_line p
  JOIN ingredient c ON c.ingredient_id = p.component_id
  JOIN v_stock_status s ON s.branch_id = 2 AND s.ingredient_id = p.component_id
 WHERE p.prepared_id = (SELECT ingredient_id FROM ingredient WHERE code = 'KOFTE-MIX')
 ORDER BY c.code;
SELECT ingredient_code, on_hand FROM v_stock_status WHERE branch_id = 2 AND ingredient_code = 'KOFTE-MIX';

\if :demo_pause
  \if :{?demo_sleep}
    SELECT pg_sleep(:demo_sleep) \g /dev/null
  \else
    \prompt '                                              [Enter: next step] ' dummy
  \endif
\endif
\echo
\echo '=== 3. Denied: the kitchen cannot write the stock ledger directly (BR6) ============'
INSERT INTO stock_movement (branch_id, ingredient_id, kind, quantity, moved_at)
VALUES (2, 1, 'ADJUSTMENT', 100, now());
