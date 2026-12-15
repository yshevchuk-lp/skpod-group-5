-- =====================================================================
-- 05_dwh / checks / verify_dwh.sql
-- Перевірки цілісності сховища після запуску (для захисту / CI).
-- Кожен рядок: назва перевірки, фактичне значення, очікуване, PASS/FAIL.
-- =====================================================================
WITH last_run AS (
    SELECT * FROM etl.etl_run ORDER BY run_id DESC LIMIT 1
),
snap AS (
    SELECT to_char(as_of_date, 'YYYYMMDD')::int AS date_key FROM last_run
),
checks AS (
    SELECT 1 AS n, 'Останній запуск завершився SUCCESS' AS check_name,
           (SELECT status FROM last_run)::text AS actual, 'SUCCESS' AS expected
    UNION ALL
    SELECT 2, 'SCD2: клієнтів з >1 актуальною версією',
           (SELECT COUNT(*) FROM (SELECT customer_id FROM dwh.dim_customer WHERE is_current
                                  GROUP BY customer_id HAVING COUNT(*) > 1) x)::text, '0'
    UNION ALL
    SELECT 3, 'SCD2: клієнтів без актуальної версії',
           (SELECT COUNT(DISTINCT customer_id) FROM dwh.dim_customer d
             WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_customer c
                               WHERE c.customer_id = d.customer_id AND c.is_current))::text, '0'
    UNION ALL
    SELECT 4, 'SCD2: перетини інтервалів valid_from..valid_to',
           (SELECT COUNT(*) FROM dwh.dim_customer a
              JOIN dwh.dim_customer b
                ON a.customer_id = b.customer_id AND a.customer_sk < b.customer_sk
               AND daterange(a.valid_from, a.valid_to, '[]') && daterange(b.valid_from, b.valid_to, '[]'))::text, '0'
    UNION ALL
    SELECT 5, 'Факт: знімок поза інтервалом своєї версії клієнта',
           (SELECT COUNT(*) FROM dwh.customer_activity_fact f
              JOIN dwh.dim_customer c ON c.customer_sk = f.customer_sk
              JOIN dwh.dim_date d ON d.date_key = f.snapshot_date_key
             WHERE d.full_date NOT BETWEEN c.valid_from AND c.valid_to)::text, '0'
    UNION ALL
    SELECT 6, 'Факт: рядків у знімку = валідні рядки staging (кількість)',
           (SELECT COUNT(*) FROM dwh.customer_activity_fact WHERE snapshot_date_key = (SELECT date_key FROM snap))::text,
           (SELECT COUNT(*) FROM staging.stg_customers WHERE dq_errors IS NULL)::text
    UNION ALL
    SELECT 7, 'Факт: сума total_spend_usd у знімку = staging',
           (SELECT COALESCE(SUM(total_spend_usd), 0) FROM dwh.customer_activity_fact
             WHERE snapshot_date_key = (SELECT date_key FROM snap))::text,
           (SELECT COALESCE(SUM(total_spend_usd), 0) FROM staging.stg_customers WHERE dq_errors IS NULL)::text
    UNION ALL
    SELECT 8, 'dim_date без пропусків (днів)',
           (SELECT COUNT(*) FROM dwh.dim_date)::text,
           (SELECT (MAX(full_date) - MIN(full_date) + 1)::text FROM dwh.dim_date)
    UNION ALL
    SELECT 9, 'Факт: клієнтів у знімку з дублями (customer_id + дата)',
           (SELECT COUNT(*) FROM (SELECT customer_id, snapshot_date_key FROM dwh.customer_activity_fact
                                  GROUP BY 1, 2 HAVING COUNT(*) > 1) x)::text, '0'
    UNION ALL
    SELECT 10, 'dim_category: категорій без шляху в ієрархії',
           (SELECT COUNT(*) FROM dwh.dim_category WHERE category_path IS NULL OR category_path = '')::text, '0'
    UNION ALL
    SELECT 11, 'Відхилено рядків (ERROR) в останньому запуску [інфо]',
           (SELECT COUNT(*) FROM etl.rejected_rows r, last_run l
             WHERE r.run_id = l.run_id AND r.severity = 'ERROR')::text, NULL
    UNION ALL
    SELECT 12, 'Версій клієнтів у dim_customer (усього / актуальних) [інфо]',
           (SELECT COUNT(*) || ' / ' || COUNT(*) FILTER (WHERE is_current) FROM dwh.dim_customer), NULL
    UNION ALL
    SELECT 13, 'Знімків у фактах (дат) [інфо]',
           (SELECT COUNT(DISTINCT snapshot_date_key)::text FROM dwh.customer_activity_fact), NULL
)
SELECT check_name, actual, expected,
       CASE WHEN expected IS NULL THEN 'INFO'
            WHEN actual = expected THEN 'PASS'
            ELSE 'FAIL' END AS result
FROM checks
ORDER BY n;
