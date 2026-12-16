-- Turns the two raw sheets of the Online Retail II dataset into the star schema used by the report.
-- Run with DuckDB from the project folder, with the raw files in raw/:
--   duckdb < sql/prepare_data.sql

-- 1. Read both sheets as text and type the columns ----------------------------------------------
CREATE OR REPLACE TEMP TABLE raw AS
SELECT
    trim(Invoice)                                      AS invoice,
    upper(trim(StockCode))                             AS product_code,
    regexp_replace(trim(Description), '\s+', ' ', 'g') AS description,
    CAST(Quantity AS INTEGER)                          AS quantity,
    strptime(InvoiceDate, '%d/%m/%Y %H:%M')            AS ordered_at,
    CAST(Price AS DECIMAL(12, 2))                      AS unit_price,
    COALESCE(TRY_CAST("Customer ID" AS INTEGER), 0)    AS customer_id,      -- 0 = guest
    CASE trim(Country) WHEN 'EIRE' THEN 'Ireland' WHEN 'RSA' THEN 'South Africa' WHEN 'USA' THEN 'United States'
                       WHEN 'Korea' THEN 'South Korea' WHEN 'European Community' THEN 'Unspecified'
                       ELSE trim(Country) END          AS country,
    sheet
FROM (
    SELECT *, 1 AS sheet FROM read_csv('raw/online_retail_II.csv', all_varchar = true)
    UNION ALL BY NAME
    SELECT *, 2 AS sheet FROM read_csv('raw/online_retail_II2.csv', all_varchar = true)
);

-- 2. Keep real product lines, once ---------------------------------------------------------------
CREATE OR REPLACE TEMP TABLE lines AS
SELECT
    row_number() OVER (ORDER BY ordered_at, invoice, product_code, quantity, unit_price) AS line_id,
    * EXCLUDE (sheet)
FROM raw
WHERE (sheet = 2 OR ordered_at < DATE '2010-12-01')        -- both sheets contain 1-9 December 2010
  AND regexp_matches(product_code, '^[0-9]{5}')            -- leaves out postage, fees and adjustments
  AND unit_price > 0                                       -- leaves out stock corrections
QUALIFY row_number() OVER (
    PARTITION BY invoice, product_code, description, quantity, ordered_at, unit_price, customer_id
) = 1;                                                     -- the same line entered twice

-- 3. Leave out orders that were fully reversed on the same day. They are typing errors, not sales
--    followed by a return. The largest is an order for 80,995 pieces cancelled after 12 minutes.
CREATE OR REPLACE TEMP TABLE reversed_lines AS
WITH numbered AS (
    SELECT *,
        CAST(ordered_at AS DATE) AS day,
        abs(quantity)            AS pieces,
        row_number() OVER (
            PARTITION BY customer_id, product_code, quantity, unit_price, CAST(ordered_at AS DATE)
            ORDER BY ordered_at, line_id
        ) AS occurrence
    FROM lines
    WHERE customer_id <> 0
)
SELECT s.line_id AS sale_id, r.line_id AS return_id
FROM numbered s
JOIN numbered r USING (customer_id, product_code, unit_price, day, pieces, occurrence)
WHERE s.quantity > 0 AND r.quantity < 0 AND r.ordered_at >= s.ordered_at;

CREATE OR REPLACE TEMP TABLE clean AS
SELECT *, CAST(ordered_at AS DATE) AS order_date, quantity < 0 AS is_return
FROM lines
WHERE line_id NOT IN (SELECT sale_id FROM reversed_lines)
  AND line_id NOT IN (SELECT return_id FROM reversed_lines)
  AND invoice <> '556444';       -- 60 baskets at 649.50 each, credited 3 minutes later as "Manual"

-- 4. Customers: first order, cohort and RFM segment ----------------------------------------------
CREATE OR REPLACE TEMP TABLE customer_facts AS
SELECT
    customer_id,
    min(order_date) FILTER (WHERE NOT is_return)          AS first_order_date,
    max(order_date) FILTER (WHERE NOT is_return)          AS last_order_date,
    count(DISTINCT invoice) FILTER (WHERE NOT is_return)  AS orders,
    sum(quantity * unit_price)                            AS net_revenue
FROM clean
WHERE customer_id <> 0
GROUP BY customer_id
HAVING first_order_date IS NOT NULL;                       -- a few customers only have returns

CREATE OR REPLACE TEMP TABLE customers AS
WITH scored AS (
    SELECT *,
        ntile(5) OVER (ORDER BY last_order_date, customer_id)      AS recency_score,
        ntile(5) OVER (ORDER BY orders, net_revenue, customer_id)  AS frequency_score
    FROM customer_facts
)
SELECT
    customer_id,
    'Customer ' || customer_id AS customer,
    first_order_date,
    year(first_order_date) || ' Q' || quarter(first_order_date) AS cohort,
    recency_score,
    frequency_score,
    CASE
        WHEN recency_score >= 4 AND frequency_score >= 4 THEN 'Champions'
        WHEN recency_score >= 3 AND frequency_score >= 3 THEN 'Loyal'
        WHEN recency_score >= 4                          THEN 'New or promising'
        WHEN recency_score = 3                           THEN 'Needs attention'
        WHEN frequency_score >= 3                        THEN 'At risk'
        ELSE 'Lost'
    END AS segment
FROM scored
UNION ALL
SELECT 0, 'Guest', NULL, NULL, NULL, NULL, 'Guest';

-- 5. Products: latest description and a category taken from its keywords ---------------------------
CREATE OR REPLACE TEMP TABLE products AS
WITH named AS (
    SELECT product_code, arg_max(description, ordered_at) AS name
    FROM clean
    WHERE description IS NOT NULL
    GROUP BY product_code
)
SELECT
    product_code,
    array_to_string([upper(w[1]) || w[2:] FOR w IN string_split(lower(name), ' ')], ' ') AS product,
    CASE
        WHEN regexp_matches(name, 'CHRISTMAS|XMAS|ADVENT|SANTA|REINDEER|SNOW|NOEL|RUDOLPH|EASTER') THEN 'Seasonal'
        WHEN regexp_matches(name, '\b(BAGS?|PURSE|LUGGAGE|BACKPACK|RUCKSACK|SHOPPER|HANDBAG)\b|LUNCH BAG') THEN 'Bags'
        WHEN regexp_matches(name, 'CANDLE|LIGHT|LAMP|LANTERN|T-LIGHT|NIGHTLIGHT|CHANDELIER') THEN 'Candles and lighting'
        WHEN regexp_matches(name, 'MUG|CUP|TEA|COFFEE|PLATE|BOWL|CAKE|KITCHEN|BAKING|JAM|DISH|JUG|GLASS|CUTLERY|SPOON|TRAY|LUNCH BOX|BOTTLE|NAPKIN|APRON|RECIPE|EGG|PAN\b|TIN\b|TINS\b|JAR|BREAD BIN|COOKIE|JELLY|ROLLING PIN|PANTRY') THEN 'Kitchen and dining'
        WHEN regexp_matches(name, 'CARD|WRAP|PAPER|NOTEBOOK|PENCIL|PEN\b|STICKER|RIBBON|TISSUE|STATIONERY|ENVELOPE|BOOK|CHALK|ERASER|RUBBER|TAPE') THEN 'Paper and stationery'
        WHEN regexp_matches(name, 'NECKLACE|BRACELET|EARRING|RING\b|JEWEL|BROOCH|BANGLE|HAIR|SCARF|GLOVE|HAT\b|UMBRELLA|PARASOL|HAND WARMER|SLIPPER|SILK FAN|SEWING|LIP GLOSS|SOMBRERO|CLIPS') THEN 'Accessories'
        WHEN regexp_matches(name, 'TOY|GAME|DOLL|CHILD|KIDS|GIRL|BOY|PLAYHOUSE|PUZZLE|SKIPPING|JIGSAW|BABY|SOLDIER|SPACEBOY|CIRCUS|PARTY|BUNTING|BALLOON|PAINT|CLAY|CRAYON|DOMINO|LUDO|SNAKES|BINGO|SPINNING TOP|KNITTING|FELTCRAFT|CRAFT') THEN 'Toys and party'
        WHEN regexp_matches(name, 'GARDEN|PLANT|FLOWER|HERB|WATERING|BIRD|POT\b|ROSE') THEN 'Garden and flowers'
        WHEN regexp_matches(name, 'FRAME|CLOCK|SIGN|HEART|HOLDER|CUSHION|DOOR|HOOK|MIRROR|DRAWER|CABINET|BOX|BASKET|DECORATION|HANGING|WALL|WICKER|METAL|WOOD|CERAMIC|DOILY|STORAGE|HOOKS|KNOB|THERMOMETER|MAGNET|BLANKET|QUILT|TOWEL|MAT\b|SOAP|BATH|BLOCK WORD|MEMOBOARD|RACK|DUCKS|BELLS|HAMMOCK') THEN 'Home decoration'
        ELSE 'Other'
    END AS category
FROM named;

-- 6. Write the star schema -----------------------------------------------------------------------
COPY (
    SELECT
        c.order_date,
        hour(c.ordered_at)                             AS order_hour,
        c.invoice,
        c.product_code,
        CASE WHEN f.customer_id IS NULL THEN 0 ELSE c.customer_id END AS customer_id,
        c.country,
        c.quantity,
        c.unit_price,
        c.is_return,
        COALESCE(c.order_date = f.first_order_date AND NOT c.is_return, false) AS is_first_order,
        CASE WHEN c.order_date >= f.first_order_date
             THEN date_diff('quarter', f.first_order_date, c.order_date) END AS quarters_since_first
    FROM clean c
    LEFT JOIN customer_facts f USING (customer_id)
    ORDER BY c.line_id
) TO 'data/sales.csv.gz' (HEADER, COMPRESSION gzip);

COPY (SELECT * FROM products ORDER BY product_code) TO 'data/products.csv' (HEADER);
COPY (
    SELECT *, CASE segment WHEN 'Champions' THEN 1 WHEN 'Loyal' THEN 2 WHEN 'New or promising' THEN 3
                           WHEN 'Needs attention' THEN 4 WHEN 'At risk' THEN 5 WHEN 'Lost' THEN 6 ELSE 7 END AS segment_order
    FROM customers ORDER BY customer_id
) TO 'data/customers.csv' (HEADER);

COPY (
    SELECT DISTINCT country,
        CASE WHEN country = 'United Kingdom' THEN 'United Kingdom'
             WHEN country IN ('Australia', 'Bahrain', 'Bermuda', 'Brazil', 'Canada', 'Hong Kong', 'Israel', 'Japan', 'Lebanon',
                              'Nigeria', 'Saudi Arabia', 'Singapore', 'South Africa', 'South Korea', 'Thailand',
                              'United Arab Emirates', 'United States', 'West Indies', 'Unspecified') THEN 'Rest of world'
             ELSE 'Europe' END AS market
    FROM clean ORDER BY country
) TO 'data/countries.csv' (HEADER);

COPY (
    SELECT
        CAST(d AS DATE)                                  AS date,
        year(d)                                          AS year,
        'Q' || quarter(d)                                AS quarter,
        month(d)                                         AS month_number,
        strftime(d, '%b')                                AS month,
        CAST(date_trunc('month', d) AS DATE)             AS month_start,
        isodow(d)                                        AS weekday_number,
        strftime(d, '%a')                                AS weekday,
        d BETWEEN (SELECT min(order_date) FROM clean) AND (SELECT max(order_date) FROM clean) AS has_data
    FROM range(DATE '2009-01-01', DATE '2012-01-01', INTERVAL 1 DAY) t(d)
) TO 'data/calendar.csv' (HEADER);
