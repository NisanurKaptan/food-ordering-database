-- Part B2, step 4: lossless-join check of the legacy_orders decomposition.
--
-- Runs entirely in temporary tables inside one transaction that is rolled back,
-- so it never touches schema food.
--   psql -X -v ON_ERROR_STOP=1 -d cmpe351_food -f normalization/b2_lossless_check.sql
--
-- Expected output:
--   section 0: every FD has 0 violations in the sample
--   section 3: 0 rows in both EXCEPT ALL directions        (lossless)
--   section 4: 0 customers whose phone set changed
--   section 5: 0 rows missing but 4 spurious rows           (a lossy design, for contrast)
--
-- Every section above ends with a DO block that raises an exception when the
-- result differs from the expected one; psql then stops with exit status 3.
-- Exit status 0 means every check passed.

\set ON_ERROR_STOP on

BEGIN;

-- ---------------------------------------------------------------------------
-- Constructed sample in the shape of the old spreadsheet (the scenario gives
-- only its columns and FDs, no rows). Rows are chosen so that:
--   * one customer has two phone numbers (1NF),
--   * the district Üsküdar is served by two branches with different fees (F5),
--   * an item was sold at an old price and later at a new menu price (F6 vs F7).
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE legacy_orders (
  order_no          integer,
  order_time        timestamp,
  branch_code       text,
  branch_name       text,
  customer_no       text,
  customer_name     text,
  customer_phones   text,
  delivery_district text,
  delivery_fee      numeric(8,2),
  courier_id        text,
  courier_name      text,
  item_code         text,
  item_name         text,
  menu_price        numeric(8,2),
  unit_price        numeric(8,2),
  quantity          integer
);

INSERT INTO legacy_orders VALUES
 (1001,'2026-03-02 12:15','KDK','Kadıköy','C001','Ayşe Yılmaz','0216 555 10 10, 0532 555 20 20','Moda',   25.00,'K07','Emre Aksoy', 'LHM','Lahmacun',     65.00, 60.00,2),
 (1001,'2026-03-02 12:15','KDK','Kadıköy','C001','Ayşe Yılmaz','0216 555 10 10, 0532 555 20 20','Moda',   25.00,'K07','Emre Aksoy', 'AYR','Ayran',        25.00, 25.00,2),
 (1002,'2026-03-02 19:40','KDK','Kadıköy','C003','Zeynep Kaya','0212 333 44 55, 0544 222 33 44','Üsküdar',35.00,'K07','Emre Aksoy', 'ADN','Adana Kebap', 280.00,280.00,1),
 (1002,'2026-03-02 19:40','KDK','Kadıköy','C003','Zeynep Kaya','0212 333 44 55, 0544 222 33 44','Üsküdar',35.00,'K07','Emre Aksoy', 'KNF','Künefe',      150.00,140.00,1),
 (1003,'2026-03-05 13:05','BJK','Beşiktaş','C002','Mehmet Demir','0533 444 11 22',              'Üsküdar',45.00,'K12','Burak Şahin','ADN','Adana Kebap', 280.00,280.00,2),
 (1003,'2026-03-05 13:05','BJK','Beşiktaş','C002','Mehmet Demir','0533 444 11 22',              'Üsküdar',45.00,'K12','Burak Şahin','AYR','Ayran',        25.00, 25.00,2),
 (1004,'2026-04-10 20:10','BJK','Beşiktaş','C003','Zeynep Kaya','0212 333 44 55, 0544 222 33 44','Ortaköy',25.00,'K12','Burak Şahin','LHM','Lahmacun',     65.00, 65.00,3),
 (1004,'2026-04-10 20:10','BJK','Beşiktaş','C003','Zeynep Kaya','0212 333 44 55, 0544 222 33 44','Ortaköy',25.00,'K12','Burak Şahin','AYR','Ayran',        25.00, 25.00,1),
 (1005,'2026-04-12 12:30','KDK','Kadıköy','C001','Ayşe Yılmaz','0216 555 10 10, 0532 555 20 20','Moda',   25.00,'K07','Emre Aksoy', 'KNF','Künefe',      150.00,150.00,1);

\echo '== 0. The sample satisfies F1-F7 (violations must be 0)'
CREATE TEMP VIEW fd_violations AS
SELECT 'F1' AS fd, count(*) AS violations FROM (SELECT order_no FROM legacy_orders GROUP BY order_no
       HAVING count(DISTINCT (order_time, branch_code, customer_no, delivery_district, courier_id)) > 1) v
UNION ALL
SELECT 'F2', count(*) FROM (SELECT customer_no FROM legacy_orders GROUP BY customer_no
       HAVING count(DISTINCT (customer_name, customer_phones)) > 1) v
UNION ALL
SELECT 'F3', count(*) FROM (SELECT branch_code FROM legacy_orders GROUP BY branch_code
       HAVING count(DISTINCT branch_name) > 1) v
UNION ALL
SELECT 'F4', count(*) FROM (SELECT courier_id FROM legacy_orders GROUP BY courier_id
       HAVING count(DISTINCT courier_name) > 1) v
UNION ALL
SELECT 'F5', count(*) FROM (SELECT branch_code, delivery_district FROM legacy_orders
       GROUP BY branch_code, delivery_district HAVING count(DISTINCT delivery_fee) > 1) v
UNION ALL
SELECT 'F6', count(*) FROM (SELECT item_code FROM legacy_orders GROUP BY item_code
       HAVING count(DISTINCT (item_name, menu_price)) > 1) v
UNION ALL
SELECT 'F7', count(*) FROM (SELECT order_no, item_code FROM legacy_orders GROUP BY order_no, item_code
       HAVING count(DISTINCT (unit_price, quantity)) > 1) v;

SELECT * FROM fd_violations ORDER BY fd;

DO $$
DECLARE
  v_bad text;
BEGIN
  SELECT string_agg(fd || '=' || violations, ', ' ORDER BY fd) INTO v_bad
    FROM fd_violations WHERE violations <> 0;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL section 0: the sample violates %', v_bad;
  END IF;
  RAISE NOTICE 'PASS section 0: the sample satisfies F1-F7';
END $$;

-- ---------------------------------------------------------------------------
-- 1. First normal form: phones move to their own relation, R keeps 15 columns.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE customer_phone AS
  SELECT DISTINCT l.customer_no, trim(p) AS phone
  FROM legacy_orders l, unnest(string_to_array(l.customer_phones, ',')) AS p;

CREATE TEMP TABLE r AS
  SELECT order_no, order_time, branch_code, branch_name, customer_no, customer_name,
         delivery_district, delivery_fee, courier_id, courier_name,
         item_code, item_name, menu_price, unit_price, quantity
  FROM legacy_orders;

-- ---------------------------------------------------------------------------
-- 2. The BCNF decomposition = projections of R (DISTINCT removes the repeats).
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE customer     AS SELECT DISTINCT customer_no, customer_name FROM r;
CREATE TEMP TABLE branch       AS SELECT DISTINCT branch_code, branch_name FROM r;
CREATE TEMP TABLE courier      AS SELECT DISTINCT courier_id, courier_name FROM r;
CREATE TEMP TABLE district_fee AS SELECT DISTINCT branch_code, delivery_district, delivery_fee FROM r;
CREATE TEMP TABLE orders       AS SELECT DISTINCT order_no, order_time, branch_code, customer_no,
                                                  delivery_district, courier_id FROM r;
CREATE TEMP TABLE item         AS SELECT DISTINCT item_code, item_name, menu_price FROM r;
CREATE TEMP TABLE order_line   AS SELECT DISTINCT order_no, item_code, unit_price, quantity FROM r;

\echo '== 2. Rows per relation (R has 9 rows)'
SELECT 'r' AS relation, count(*) AS row_count FROM r
UNION ALL SELECT 'customer_phone', count(*) FROM customer_phone
UNION ALL SELECT 'customer',       count(*) FROM customer
UNION ALL SELECT 'branch',         count(*) FROM branch
UNION ALL SELECT 'courier',        count(*) FROM courier
UNION ALL SELECT 'district_fee',   count(*) FROM district_fee
UNION ALL SELECT 'orders',         count(*) FROM orders
UNION ALL SELECT 'item',           count(*) FROM item
UNION ALL SELECT 'order_line',     count(*) FROM order_line;

-- ---------------------------------------------------------------------------
-- 3. Join the relations back on their common attributes and compare with R.
--    EXCEPT ALL keeps duplicates, so it also catches a row that comes back twice.
-- ---------------------------------------------------------------------------
CREATE TEMP VIEW r_joined AS
  SELECT o.order_no, o.order_time, o.branch_code, b.branch_name, o.customer_no, c.customer_name,
         o.delivery_district, d.delivery_fee, o.courier_id, k.courier_name,
         ol.item_code, i.item_name, i.menu_price, ol.unit_price, ol.quantity
  FROM order_line ol
  JOIN orders       o ON o.order_no    = ol.order_no
  JOIN item         i ON i.item_code   = ol.item_code
  JOIN customer     c ON c.customer_no = o.customer_no
  JOIN branch       b ON b.branch_code = o.branch_code
  JOIN courier      k ON k.courier_id  = o.courier_id
  JOIN district_fee d ON d.branch_code = o.branch_code
                     AND d.delivery_district = o.delivery_district;

\echo '== 3. Lossless check (both counts must be 0)'
CREATE TEMP VIEW lossless_diff AS
SELECT 'R minus join (rows lost)'       AS direction, count(*) AS row_count
FROM (SELECT * FROM r EXCEPT ALL SELECT * FROM r_joined) x
UNION ALL
SELECT 'join minus R (spurious rows)', count(*)
FROM (SELECT * FROM r_joined EXCEPT ALL SELECT * FROM r) x;

SELECT * FROM lossless_diff ORDER BY direction DESC;

DO $$
DECLARE
  v_bad text;
BEGIN
  SELECT string_agg(direction || '=' || row_count, ', ' ORDER BY direction DESC) INTO v_bad
    FROM lossless_diff WHERE row_count <> 0;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL section 3: the decomposition is not lossless: %', v_bad;
  END IF;
  RAISE NOTICE 'PASS section 3: the join returns exactly R';
END $$;

\echo '== 4. Phone numbers survive the 1NF step (must be 0)'
CREATE TEMP VIEW phone_diff AS
SELECT count(*) AS customers_with_changed_phones
FROM (SELECT DISTINCT customer_no, customer_phones FROM legacy_orders) l
WHERE (SELECT array_agg(trim(p) ORDER BY trim(p))
       FROM unnest(string_to_array(l.customer_phones, ',')) AS p)
      IS DISTINCT FROM
      (SELECT array_agg(cp.phone ORDER BY cp.phone)
       FROM customer_phone cp WHERE cp.customer_no = l.customer_no);

SELECT * FROM phone_diff;

DO $$
DECLARE
  v_n bigint;
BEGIN
  SELECT customers_with_changed_phones INTO v_n FROM phone_diff;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'FAIL section 4: the phone set of % customers changed', v_n;
  END IF;
  RAISE NOTICE 'PASS section 4: every phone number survives the 1NF step';
END $$;

-- ---------------------------------------------------------------------------
-- 5. Contrast: a lossy design. The fee table forgets the branch, so it is joined
--    on delivery_district alone, which is not a key of either side.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE district_fee_lossy AS
  SELECT DISTINCT delivery_district, delivery_fee FROM r;

CREATE TEMP VIEW r_joined_lossy AS
  SELECT o.order_no, o.order_time, o.branch_code, b.branch_name, o.customer_no, c.customer_name,
         o.delivery_district, d.delivery_fee, o.courier_id, k.courier_name,
         ol.item_code, i.item_name, i.menu_price, ol.unit_price, ol.quantity
  FROM order_line ol
  JOIN orders             o ON o.order_no    = ol.order_no
  JOIN item               i ON i.item_code   = ol.item_code
  JOIN customer           c ON c.customer_no = o.customer_no
  JOIN branch             b ON b.branch_code = o.branch_code
  JOIN courier            k ON k.courier_id  = o.courier_id
  JOIN district_fee_lossy d ON d.delivery_district = o.delivery_district;

\echo '== 5. Lossy contrast (expected: 0 lost, 4 spurious)'
CREATE TEMP VIEW lossy_diff AS
SELECT 'R minus join (rows lost)'       AS direction, count(*) AS row_count
FROM (SELECT * FROM r EXCEPT ALL SELECT * FROM r_joined_lossy) x
UNION ALL
SELECT 'join minus R (spurious rows)', count(*)
FROM (SELECT * FROM r_joined_lossy EXCEPT ALL SELECT * FROM r) x;

SELECT * FROM lossy_diff ORDER BY direction DESC;

-- Here a difference is expected. It proves that the comparison used in section 3
-- does detect a lossy join, so the zeros there are not empty results by accident.
DO $$
DECLARE
  v_lost     bigint;
  v_spurious bigint;
BEGIN
  SELECT row_count INTO STRICT v_lost     FROM lossy_diff WHERE direction LIKE 'R minus join%';
  SELECT row_count INTO STRICT v_spurious FROM lossy_diff WHERE direction LIKE 'join minus R%';
  IF (v_lost, v_spurious) IS DISTINCT FROM (0::bigint, 4::bigint) THEN
    RAISE EXCEPTION 'FAIL section 5: expected 0 lost and 4 spurious rows, got % and %',
      v_lost, v_spurious;
  END IF;
  RAISE NOTICE 'PASS section 5: the lossy design is detected (0 lost, 4 spurious)';
END $$;

ROLLBACK;
