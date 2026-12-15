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
UPDATE staging.stg_customers  SET dq_errors = NULL, dq_warnings = NULL WHERE dq_errors IS NOT NULL OR dq_warnings IS NOT NULL;

-- 1. Категорії
UPDATE staging.stg_categories s
SET dq_errors = NULLIF(concat_ws('; ',
        CASE WHEN s.category_id IS NULL THEN 'category_id is NULL' END,
        CASE WHEN s.category_name IS NULL OR btrim(s.category_name) = '' THEN 'category_name is empty' END,
        CASE WHEN s.parent_category_id IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM staging.stg_categories p WHERE p.category_id = s.parent_category_id)
             THEN 'unknown parent_category_id' END
    ), '');

-- 2. Клієнти
WITH dup AS (
    SELECT customer_id FROM staging.stg_customers GROUP BY customer_id HAVING COUNT(*) > 1
)
UPDATE staging.stg_customers s
SET dq_errors = NULLIF(concat_ws('; ',
        CASE WHEN s.customer_id IS NULL OR btrim(s.customer_id) = '' THEN 'customer_id is empty' END,
        CASE WHEN s.customer_id IN (SELECT customer_id FROM dup) THEN 'duplicate customer_id' END,
        CASE WHEN NOT EXISTS (SELECT 1 FROM staging.stg_categories c
                              WHERE c.category_id = s.preferred_category_id AND c.dq_errors IS NULL)
              AND NOT EXISTS (SELECT 1 FROM dwh.dim_category d WHERE d.category_id = s.preferred_category_id)
             THEN 'unknown or rejected preferred_category_id' END,
        CASE WHEN s.registration_date IS NULL THEN 'registration_date is NULL'
             WHEN s.registration_date > current_setting('etl.as_of_date')::date THEN 'registration_date is in the future' END,
        CASE WHEN s.membership_tier IS NULL
               OR s.membership_tier NOT IN ('Free', 'Silver', 'Gold', 'Platinum') THEN 'invalid membership_tier' END,
        CASE WHEN s.total_orders IS NULL OR s.total_orders < 0 THEN 'total_orders < 0 or NULL' END,
        CASE WHEN s.total_spend_usd IS NULL OR s.total_spend_usd < 0 THEN 'total_spend_usd < 0 or NULL' END,
        CASE WHEN s.returns_made > s.total_orders THEN 'returns_made > total_orders' END
    ), ''),
    dq_warnings = NULLIF(concat_ws('; ',
        CASE WHEN s.age IS NOT NULL AND s.age NOT BETWEEN 14 AND 100
             THEN 'age ' || s.age || ' out of range 14..100 -> set NULL' END,
        CASE WHEN s.country IS NULL OR btrim(s.country) = '' THEN 'country is empty -> ''Unknown''' END,
        CASE WHEN s.gender IS NULL OR btrim(s.gender) = '' THEN 'gender is empty -> ''Unknown''' END,
        CASE WHEN s.avg_review_score IS NOT NULL AND s.avg_review_score NOT BETWEEN 1 AND 5
             THEN 'avg_review_score ' || s.avg_review_score || ' out of 1..5 -> set NULL' END,
        CASE WHEN s.avg_review_score IS NOT NULL AND COALESCE(s.reviews_given, 0) = 0
             THEN 'avg_review_score present but reviews_given = 0 -> set NULL' END,
        CASE WHEN s.days_since_last_purchase < 0
             THEN 'days_since_last_purchase < 0 -> set NULL'
             WHEN s.days_since_last_purchase IS NOT NULL AND s.registration_date IS NOT NULL
              AND current_setting('etl.as_of_date')::date - s.days_since_last_purchase < s.registration_date
             THEN 'last purchase date earlier than registration_date -> days_since_last_purchase set NULL' END
    ), '');

-- 3. Пишемо в карантин (ERROR і WARNING)
INSERT INTO etl.rejected_rows (run_id, source_table, natural_key, severity, reason, raw_row)
SELECT current_setting('etl.run_id')::bigint, x.source_table, x.natural_key, x.severity, x.reason, x.raw_row
FROM (
    SELECT 'stg_categories' AS source_table, category_id::text AS natural_key, 'ERROR' AS severity, dq_errors AS reason,
           to_jsonb(s) - 'dq_errors' - 'dq_warnings' AS raw_row
    FROM staging.stg_categories s WHERE dq_errors IS NOT NULL
    UNION ALL
    SELECT 'stg_customers', customer_id, 'ERROR', dq_errors, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_customers s WHERE dq_errors IS NOT NULL
    UNION ALL
    SELECT 'stg_customers', customer_id, 'WARNING', dq_warnings, to_jsonb(s) - 'dq_errors' - 'dq_warnings'
    FROM staging.stg_customers s WHERE dq_warnings IS NOT NULL AND dq_errors IS NULL
) x;

-- 4. Застосовуємо виправлення для WARNING
UPDATE staging.stg_customers SET age = NULL WHERE age IS NOT NULL AND age NOT BETWEEN 14 AND 100;
UPDATE staging.stg_customers SET country = 'Unknown' WHERE country IS NULL OR btrim(country) = '';
UPDATE staging.stg_customers SET gender = 'Unknown' WHERE gender IS NULL OR btrim(gender) = '';
UPDATE staging.stg_customers SET avg_review_score = NULL
WHERE avg_review_score IS NOT NULL
  AND (avg_review_score NOT BETWEEN 1 AND 5 OR COALESCE(reviews_given, 0) = 0);
UPDATE staging.stg_customers SET days_since_last_purchase = NULL
WHERE days_since_last_purchase < 0
   OR (days_since_last_purchase IS NOT NULL AND registration_date IS NOT NULL
       AND current_setting('etl.as_of_date')::date - days_since_last_purchase < registration_date);

-- 5. Лічильники для etl_log
SELECT
    (SELECT COUNT(*) FROM staging.stg_customers) + (SELECT COUNT(*) FROM staging.stg_categories) AS rows_read,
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
