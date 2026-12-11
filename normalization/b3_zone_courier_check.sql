-- Part B3: zone_courier(district, branch_code, courier_id), a 3NF-but-not-BCNF case.
--
-- Shows that after the BCNF decomposition the FD
--   district, branch_code -> courier_id
-- can no longer be enforced inside one table, and that the chosen design
-- (keep the 3NF table, enforce courier_id -> branch_code with a composite FK)
-- rejects violations of both FDs.
--
-- Temporary tables in one transaction that is rolled back; schema food is not touched.
--   psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f normalization/b3_zone_courier_check.sql
--
-- Expected output:
--   section 1: the BCNF tables accept a second KDK courier for Moda; 1 violating group
--   section 2: PASS for every test; each rejection names the constraint that fired
--
-- A result that differs from the expected one raises an exception; psql then
-- stops with exit status 3. Exit status 0 means every check passed.

\set ON_ERROR_STOP on

BEGIN;

-- Constructed sample. Üsküdar is served by two branches; courier K12 covers two
-- districts, so courier_id does not determine district.
--   KDK couriers: K07, K09        BJK courier: K12

-- ---------------------------------------------------------------------------
-- 1. BCNF decomposition: courier_branch(courier_id -> branch_code)
--                       + district_courier(district, courier_id)
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE courier_branch (
  courier_id  text PRIMARY KEY,
  branch_code text NOT NULL
);

CREATE TEMP TABLE district_courier (
  district   text,
  courier_id text REFERENCES courier_branch,
  PRIMARY KEY (district, courier_id)
);

INSERT INTO courier_branch VALUES ('K07','KDK'), ('K09','KDK'), ('K12','BJK');
INSERT INTO district_courier VALUES
  ('Moda','K07'), ('Üsküdar','K09'), ('Üsküdar','K12'), ('Ortaköy','K12');

-- Moda gets a second KDK courier. Each table on its own is still valid,
-- so the database accepts it.
INSERT INTO district_courier VALUES ('Moda','K09');

\echo '== 1. BCNF tables: (district, branch) pairs with more than one courier (G1 broken)'
CREATE TEMP VIEW g1_violations AS
SELECT d.district, c.branch_code, string_agg(d.courier_id, ', ' ORDER BY d.courier_id) AS couriers
FROM district_courier d
JOIN courier_branch c USING (courier_id)
GROUP BY d.district, c.branch_code
HAVING count(*) > 1;

SELECT * FROM g1_violations;

-- The violation is expected: exactly one group, Moda/KDK with K07 and K09.
DO $$
DECLARE
  v_got text;
BEGIN
  SELECT string_agg(format('(%s, %s: %s)', district, branch_code, couriers), ' '
                    ORDER BY district, branch_code) INTO v_got
    FROM g1_violations;
  IF v_got IS DISTINCT FROM '(Moda, KDK: K07, K09)' THEN
    RAISE EXCEPTION 'FAIL section 1: expected (Moda, KDK: K07, K09), got %',
      coalesce(v_got, 'no violation');
  END IF;
  RAISE NOTICE 'PASS section 1: the BCNF tables accept the G1 violation %', v_got;
END $$;

-- ---------------------------------------------------------------------------
-- 2. Chosen design: keep the 3NF table and enforce both FDs with constraints.
--    Every constraint has an explicit name, so a test can check that the row was
--    rejected by the constraint it targets and not by another one.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE courier (
  courier_id  text NOT NULL,
  branch_code text NOT NULL,
  CONSTRAINT courier_pk            PRIMARY KEY (courier_id),
  CONSTRAINT courier_branch_unique UNIQUE (courier_id, branch_code)  -- target of the composite FK
);

CREATE TEMP TABLE zone_courier (
  district    text NOT NULL,
  branch_code text NOT NULL,
  courier_id  text NOT NULL,
  CONSTRAINT zc_g1_pk       PRIMARY KEY (district, branch_code),     -- G1, candidate key 1
  CONSTRAINT zc_key2_unique UNIQUE (district, courier_id),           -- candidate key 2
  CONSTRAINT zc_g2_fk       FOREIGN KEY (courier_id, branch_code)
                            REFERENCES courier (courier_id, branch_code)  -- G2
);

INSERT INTO courier VALUES ('K07','KDK'), ('K09','KDK'), ('K12','BJK');
INSERT INTO zone_courier VALUES
  ('Moda','KDK','K07'), ('Üsküdar','KDK','K09'), ('Üsküdar','BJK','K12'), ('Ortaköy','BJK','K12');

-- Tries one insert and prints PASS if it is rejected by the expected constraint
-- (or accepted, when expected_constraint is NULL). Any other outcome raises an
-- exception.
-- Every test is independent: the inner block is a savepoint, and an accepted row
-- is undone too (by raising 'undo'), so no test sees rows from an earlier one.
CREATE FUNCTION pg_temp.expect(test_name text, v_district text, v_branch text,
                               v_courier text, expected_constraint text)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  fired text;
BEGIN
  BEGIN
    INSERT INTO zone_courier VALUES (v_district, v_branch, v_courier);
    RAISE EXCEPTION 'undo' USING ERRCODE = 'P0001';   -- accepted: roll it back
  EXCEPTION
    WHEN unique_violation OR foreign_key_violation THEN
      GET STACKED DIAGNOSTICS fired = CONSTRAINT_NAME;
    WHEN raise_exception THEN
      fired := NULL;                                  -- the row was accepted
  END;

  IF fired IS NOT DISTINCT FROM expected_constraint THEN
    RAISE NOTICE 'PASS %: (%, %, %) %', test_name, v_district, v_branch, v_courier,
      coalesce('rejected by ' || fired, 'accepted');
  ELSE
    RAISE EXCEPTION 'FAIL %: (%, %, %) expected %, got %', test_name, v_district, v_branch,
      v_courier, coalesce(expected_constraint, 'accepted'), coalesce(fired, 'accepted');
  END IF;
END $$;

\echo '== 2. Chosen design: constraint tests'
-- Each of the first three rows breaks exactly one rule.
SELECT pg_temp.expect('G1',    'Moda',    'KDK', 'K09', 'zc_g1_pk');  -- second KDK courier for Moda
SELECT pg_temp.expect('G2',    'Beyoğlu', 'BJK', 'K07', 'zc_g2_fk');  -- K07 works for KDK, not BJK
SELECT pg_temp.expect('valid', 'Moda',    'BJK', 'K12', NULL);        -- BJK also serves Moda

-- This row breaks two rules at once: (Moda, K07) already exists AND K07 is not
-- a BJK courier. PostgreSQL checks unique indexes while it inserts the row and
-- checks foreign keys afterwards, so the unique constraint is reported, not the FK.
SELECT pg_temp.expect('order', 'Moda',    'BJK', 'K07', 'zc_key2_unique');

ROLLBACK;
