-- =====================================================================
-- 05_dwh / etl / 10_data_quality.sql
-- Перевірки якості staging-даних.
--   ERROR   -> рядок не йде далі (dq_errors IS NOT NULL) і потрапляє в etl.rejected_rows
--   WARNING -> рядок виправляється (напр. age -> NULL), завантажується, і теж логується
-- Параметри сесії (ставить оркестратор, для ручного запуску - SET):
--   SET etl.run_id = '1';  SET etl.as_of_date = '2026-12-14';
-- Останній SELECT повертає лічильники для etl_log.
-- =====================================================================

-- 0. Скидаємо позначки (на випадок повторного запуску кроку)
UPDATE staging.stg_categories SET dq_errors = NULL, dq_warnings = NULL WHERE dq_errors IS NOT NULL OR dq_warnings IS NOT NULL;
UPDATE staging.stg_products   SET dq_errors = NULL, dq_warnings = NULL WHERE dq_errors IS NOT NULL OR dq_warnings IS NOT NULL;
UPDATE staging.stg_customers  SET dq_errors = NULL, dq_warnings = NULL WHERE dq_errors IS NOT NULL OR dq_warnings IS NOT NULL;
UPDATE staging.stg_orders     SET dq_errors = NULL, dq_warnings = NULL WHERE dq_errors IS NOT NULL OR dq_warnings IS NOT NULL;

-- 1. Категорії
UPDATE staging.stg_categories s
SET dq_errors = NULLIF(concat_ws('; ',
        CASE WHEN s.category_id IS NULL THEN 'category_id is NULL' END,
        CASE WHEN s.category_name IS NULL OR btrim(s.category_name) = '' THEN 'category_name is empty' END,
        CASE WHEN s.parent_category_id IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM staging.stg_categories p WHERE p.category_id = s.parent_category_id)
             THEN 'unknown parent_category_id' END
    ), '');

-- 2. Товари
UPDATE staging.stg_products s
SET dq_errors = NULLIF(concat_ws('; ',
        CASE WHEN s.product_id IS NULL THEN 'product_id is NULL' END,
        CASE WHEN s.product_name IS NULL OR btrim(s.product_name) = '' THEN 'product_name is empty' END,
        CASE WHEN NOT EXISTS (SELECT 1 FROM staging.stg_categories c
                              WHERE c.category_id = s.category_id AND c.dq_errors IS NULL)
             THEN 'unknown category_id' END,
        CASE WHEN s.base_price_usd < 0 THEN 'base_price_usd < 0' END
    ), '');

-- 3. Клієнти
WITH dup AS (
    SELECT customer_id FROM staging.stg_customers GROUP BY customer_id HAVING COUNT(*) > 1
)
UPDATE staging.stg_customers s
SET dq_errors = NULLIF(concat_ws('; ',
        CASE WHEN s.customer_id IS NULL OR btrim(s.customer_id) = '' THEN 'customer_id is empty' END,
        CASE WHEN s.customer_id IN (SELECT customer_id FROM dup) THEN 'duplicate customer_id' END
    ), ''),
    dq_warnings = NULLIF(concat_ws('; ',
        CASE WHEN s.age IS NOT NULL AND s.age NOT BETWEEN 14 AND 100
             THEN 'age ' || s.age || ' out of range 14..100 -> set NULL' END,
        CASE WHEN s.country IS NULL OR btrim(s.country) = '' THEN 'country is empty -> ''Unknown''' END
    ), '');

-- 4. Замовлення
WITH dup AS (
    SELECT order_id FROM staging.stg_orders GROUP BY order_id HAVING COUNT(*) > 1
)
UPDATE staging.stg_orders o
SET dq_errors = NULLIF(concat_ws('; ',
        CASE WHEN o.order_id IS NULL THEN 'order_id is NULL' END,
        CASE WHEN o.order_id IN (SELECT order_id FROM dup) THEN 'duplicate order_id' END,
        CASE WHEN NOT EXISTS (SELECT 1 FROM staging.stg_customers c
                              WHERE c.customer_id = o.customer_id AND c.dq_errors IS NULL)
              AND NOT EXISTS (SELECT 1 FROM dwh.dim_customer d
                              WHERE d.customer_id = o.customer_id AND d.is_current)
             THEN 'unknown or rejected customer_id' END,
        CASE WHEN NOT EXISTS (SELECT 1 FROM staging.stg_products p
                              WHERE p.product_id = o.product_id AND p.dq_errors IS NULL)
              AND NOT EXISTS (SELECT 1 FROM dwh.dim_product d WHERE d.product_id = o.product_id)
             THEN 'unknown or rejected product_id' END,
        CASE WHEN o.order_date IS NULL THEN 'order_date is NULL'
             WHEN o.order_date > current_setting('etl.as_of_date')::date THEN 'order_date is in the future' END,
        CASE WHEN o.quantity IS NULL OR o.quantity <= 0 THEN 'quantity <= 0' END,
        CASE WHEN o.unit_price_usd IS NULL OR o.unit_price_usd <= 0 THEN 'unit_price_usd <= 0' END,
        CASE WHEN o.total_amount_usd IS NULL OR o.total_amount_usd < 0 THEN 'total_amount_usd < 0' END,
        CASE WHEN o.delivery_date < o.order_date THEN 'delivery_date before order_date' END
    ), ''),
    dq_warnings = NULLIF(concat_ws('; ',
        CASE WHEN o.customer_rating IS NOT NULL AND o.customer_rating NOT BETWEEN 1 AND 5
             THEN 'customer_rating ' || o.customer_rating || ' out of 1..5 -> set NULL' END
    ), '');

-- 5. Пишемо в карантин (ERROR і WARNING)
INSERT INTO etl.rejected_rows (run_id, source_table, natural_key, severity, reason, raw_row)
SELECT current_setting('etl.run_id')::bigint, x.source_table, x.natural_key, x.severity, x.reason, x.raw_row
FROM (
    SELECT 'stg_categories' AS source_table, category_id::text AS natural_key, 'ERROR' AS severity, dq_errors AS reason,
           to_jsonb(s) - 'dq_errors' - 'dq_warnings' AS raw_row
    FROM staging.stg_categories s WHERE dq_errors IS NOT NULL
    UNION ALL
    SELECT 'stg_products', product_id::text, 'ERROR', dq_errors, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_products s WHERE dq_errors IS NOT NULL
    UNION ALL
    SELECT 'stg_customers', customer_id, 'ERROR', dq_errors, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_customers s WHERE dq_errors IS NOT NULL
    UNION ALL
    SELECT 'stg_customers', customer_id, 'WARNING', dq_warnings, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_customers s WHERE dq_warnings IS NOT NULL AND dq_errors IS NULL
    UNION ALL
    SELECT 'stg_orders', order_id, 'ERROR', dq_errors, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_orders s WHERE dq_errors IS NOT NULL
    UNION ALL
    SELECT 'stg_orders', order_id, 'WARNING', dq_warnings, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_orders s WHERE dq_warnings IS NOT NULL AND dq_errors IS NULL
) x;

-- 6. Застосовуємо виправлення для WARNING
UPDATE staging.stg_customers SET age = NULL WHERE age IS NOT NULL AND age NOT BETWEEN 14 AND 100;
UPDATE staging.stg_customers SET country = 'Unknown' WHERE country IS NULL OR btrim(country) = '';
UPDATE staging.stg_orders    SET customer_rating = NULL
WHERE customer_rating IS NOT NULL AND customer_rating NOT BETWEEN 1 AND 5;

-- 7. Лічильники для etl_log
SELECT
    (SELECT COUNT(*) FROM staging.stg_orders) + (SELECT COUNT(*) FROM staging.stg_customers)
  + (SELECT COUNT(*) FROM staging.stg_products) + (SELECT COUNT(*) FROM staging.stg_categories) AS rows_read,
    0 AS rows_inserted,
    0 AS rows_updated,
    (SELECT COUNT(*) FROM etl.rejected_rows
      WHERE run_id = current_setting('etl.run_id')::bigint AND severity = 'ERROR') AS rows_rejected,
    jsonb_build_object(
        'errors_by_table', (SELECT COALESCE(jsonb_object_agg(source_table, n), '{}'::jsonb) FROM (
                               SELECT source_table, COUNT(*) n FROM etl.rejected_rows
                               WHERE run_id = current_setting('etl.run_id')::bigint AND severity = 'ERROR'
                               GROUP BY source_table) t),
        'warnings', (SELECT COUNT(*) FROM etl.rejected_rows
                     WHERE run_id = current_setting('etl.run_id')::bigint AND severity = 'WARNING')
    ) AS details;
