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
--   section 2: PASS for both rejected inserts and PASS for the valid insert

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

\echo '== 1. BCNF tables: (district, branch) pairs with more than one courier (FD1 broken)'
SELECT d.district, c.branch_code, string_agg(d.courier_id, ', ' ORDER BY d.courier_id) AS couriers
FROM district_courier d
JOIN courier_branch c USING (courier_id)
GROUP BY d.district, c.branch_code
HAVING count(*) > 1;

-- ---------------------------------------------------------------------------
-- 2. Chosen design: keep the 3NF table and enforce both FDs with constraints.
--    FD1 district, branch_code -> courier_id : PRIMARY KEY (district, branch_code)
--    FD2 courier_id -> branch_code           : composite FK (courier_id, branch_code)
--                                              to the courier table, where
--                                              courier_id is the key
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE courier (
  courier_id  text PRIMARY KEY,
  branch_code text NOT NULL,
  UNIQUE (courier_id, branch_code)          -- target of the composite FK
);

CREATE TEMP TABLE zone_courier (
  district    text NOT NULL,
  branch_code text NOT NULL,
  courier_id  text NOT NULL,
  PRIMARY KEY (district, branch_code),      -- FD1, candidate key 1
  UNIQUE (district, courier_id),            -- candidate key 2
  FOREIGN KEY (courier_id, branch_code) REFERENCES courier (courier_id, branch_code)  -- FD2
);

INSERT INTO courier VALUES ('K07','KDK'), ('K09','KDK'), ('K12','BJK');
INSERT INTO zone_courier VALUES
  ('Moda','KDK','K07'), ('Üsküdar','KDK','K09'), ('Üsküdar','BJK','K12'), ('Ortaköy','BJK','K12');

\echo '== 2. Chosen design: constraint tests'
DO $$
BEGIN
  INSERT INTO zone_courier VALUES ('Moda','KDK','K09');   -- second KDK courier for Moda
  RAISE NOTICE 'FAIL FD1: second courier for (Moda, KDK) was accepted';
EXCEPTION WHEN unique_violation THEN
  RAISE NOTICE 'PASS FD1: second courier for (Moda, KDK) rejected';
END $$;

DO $$
BEGIN
  -- A district K07 does not cover yet, so only FD2 can stop this row.
  INSERT INTO zone_courier VALUES ('Beyoğlu','BJK','K07'); -- K07 works for KDK, not BJK
  RAISE NOTICE 'FAIL FD2: K07 listed under the wrong branch was accepted';
EXCEPTION WHEN foreign_key_violation THEN
  RAISE NOTICE 'PASS FD2: (Beyoğlu, BJK, K07) rejected, K07 works for KDK';
END $$;

DO $$
BEGIN
  INSERT INTO zone_courier VALUES ('Moda','BJK','K12');   -- BJK also serves Moda, with its own courier
  RAISE NOTICE 'PASS valid: (Moda, BJK, K12) accepted';
EXCEPTION WHEN others THEN
  RAISE NOTICE 'FAIL valid: (Moda, BJK, K12) rejected: %', SQLERRM;
END $$;

ROLLBACK;
