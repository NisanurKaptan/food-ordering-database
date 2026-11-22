-- Drops only this project's schema and roles, so build.sh can start from empty.
-- Other schemas and roles in the cluster are not touched.

SET client_min_messages = warning;   -- hide the long "drop cascades to ..." notice

DROP SCHEMA IF EXISTS food CASCADE;

-- Roles are cluster-wide. A role that still owns objects or holds privileges
-- cannot be dropped, so first remove what it owns in this database.
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY[
    -- demo login users (members of the clerk-like roles)
    'demo_order_clerk', 'demo_kitchen_clerk',
    -- group roles required by the scenario
    'food_admin', 'order_clerk', 'kitchen_clerk', 'dispatcher',
    'purchasing_officer', 'support_agent', 'auditor'
  ]
  LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('DROP OWNED BY %I', r);
      EXECUTE format('DROP ROLE %I', r);
    END IF;
  END LOOP;
END
$$;
