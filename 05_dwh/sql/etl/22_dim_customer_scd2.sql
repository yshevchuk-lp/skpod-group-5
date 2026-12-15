-- =====================================================================
-- 05_dwh / etl / 22_dim_customer_scd2.sql
-- dim_customer = SCD Type 2 (+ SCD1 для "незмінних" атрибутів).
--
-- Алгоритм (as_of = current_setting('etl.as_of_date')):
--   0. Захист: as_of не може бути раніше за вже існуючу версію.
--   1. Рахуємо md5 від SCD2-атрибутів джерела (country, membership_tier,
--      newsletter_subscribed, churned) і порівнюємо з scd2_hash актуальної версії.
--   2. Якщо актуальна версія створена ТОГО Ж дня (valid_from = as_of) -> правимо її на місці
--      (інакше вийшов би інтервал valid_from > valid_to).
--   3. Інакше закриваємо стару версію: valid_to = as_of - 1, is_current = false.
--   4. Вставляємо нові версії: valid_from = as_of для змінених,
--      valid_from = 1900-01-01 для нових клієнтів (щоб покрити всі історичні замовлення).
--   5. SCD1-атрибути (age, gender, acquisition_channel, registration_date)
--      перезаписуємо в усіх версіях клієнта.
-- Повторний запуск з тими ж даними нічого не змінює (ідемпотентність).
-- =====================================================================

DO $$
DECLARE
    v_as_of date := current_setting('etl.as_of_date')::date;
BEGIN
    IF EXISTS (SELECT 1 FROM dwh.dim_customer WHERE is_current AND valid_from > v_as_of) THEN
        RAISE EXCEPTION 'as_of_date % is earlier than the latest SCD2 version in dim_customer. Run with a later --as-of.', v_as_of;
    END IF;
END $$;

CREATE TEMP TABLE tmp_cust ON COMMIT DROP AS
SELECT customer_id, country, membership_tier, newsletter_subscribed, churned,
       age, gender, acquisition_channel, registration_date,
       md5(concat_ws('|',
           COALESCE(country, '~'),
           COALESCE(membership_tier, '~'),
           COALESCE(newsletter_subscribed::text, '~'),
           COALESCE(churned::text, '~'))) AS scd2_hash
FROM staging.stg_customers
WHERE dq_errors IS NULL;
CREATE INDEX ON tmp_cust(customer_id);
ANALYZE tmp_cust;

CREATE TEMP TABLE tmp_stats (metric TEXT, n BIGINT) ON COMMIT DROP;

-- 2. Зміна в той самий день -> виправляємо поточну версію на місці
WITH u AS (
    UPDATE dwh.dim_customer d
       SET country = s.country, membership_tier = s.membership_tier,
           newsletter_subscribed = s.newsletter_subscribed, churned = s.churned,
           scd2_hash = s.scd2_hash,
           updated_run_id = current_setting('etl.run_id')::bigint, updated_at = now()
      FROM tmp_cust s
     WHERE d.customer_id = s.customer_id
       AND d.is_current
       AND d.scd2_hash <> s.scd2_hash
       AND d.valid_from = current_setting('etl.as_of_date')::date
    RETURNING 1
)
INSERT INTO tmp_stats SELECT 'same_day_corrections', COUNT(*) FROM u;

-- 3. Закриваємо версії, у яких змінились SCD2-атрибути
WITH u AS (
    UPDATE dwh.dim_customer d
       SET valid_to   = current_setting('etl.as_of_date')::date - 1,
           is_current = FALSE,
           updated_run_id = current_setting('etl.run_id')::bigint, updated_at = now()
      FROM tmp_cust s
     WHERE d.customer_id = s.customer_id
       AND d.is_current
       AND d.scd2_hash <> s.scd2_hash
    RETURNING 1
)
INSERT INTO tmp_stats SELECT 'closed_versions', COUNT(*) FROM u;

-- 4. Нові клієнти + нові версії змінених клієнтів
WITH i AS (
    INSERT INTO dwh.dim_customer
        (customer_id, country, membership_tier, newsletter_subscribed, churned,
         age, gender, acquisition_channel, registration_date,
         scd2_hash, valid_from, valid_to, is_current, inserted_run_id, updated_run_id)
    SELECT s.customer_id, s.country, s.membership_tier, s.newsletter_subscribed, s.churned,
           s.age, s.gender, s.acquisition_channel, s.registration_date,
           s.scd2_hash,
           CASE WHEN EXISTS (SELECT 1 FROM dwh.dim_customer h WHERE h.customer_id = s.customer_id)
                THEN current_setting('etl.as_of_date')::date      -- нова версія існуючого клієнта
                ELSE DATE '1900-01-01'                            -- перша версія нового клієнта
           END,
           DATE '9999-12-31',
           TRUE,
           current_setting('etl.run_id')::bigint,
           current_setting('etl.run_id')::bigint
    FROM tmp_cust s
    WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_customer d
                      WHERE d.customer_id = s.customer_id AND d.is_current)
    RETURNING valid_from
)
INSERT INTO tmp_stats
SELECT CASE WHEN valid_from = DATE '1900-01-01' THEN 'new_customers' ELSE 'new_versions' END, COUNT(*)
FROM i GROUP BY 1;

-- 5. SCD1-атрибути: перезапис у всіх версіях
WITH u AS (
    UPDATE dwh.dim_customer d
       SET age = s.age, gender = s.gender,
           acquisition_channel = s.acquisition_channel, registration_date = s.registration_date,
           updated_run_id = current_setting('etl.run_id')::bigint, updated_at = now()
      FROM tmp_cust s
     WHERE d.customer_id = s.customer_id
       AND (d.age, d.gender, d.acquisition_channel, d.registration_date)
           IS DISTINCT FROM
           (s.age, s.gender, s.acquisition_channel, s.registration_date)
    RETURNING 1
)
INSERT INTO tmp_stats SELECT 'scd1_overwrites', COUNT(*) FROM u;

-- Лічильники для etl_log
SELECT (SELECT COUNT(*) FROM tmp_cust) AS rows_read,
       COALESCE(SUM(n) FILTER (WHERE metric IN ('new_customers', 'new_versions')), 0) AS rows_inserted,
       COALESCE(SUM(n) FILTER (WHERE metric IN ('closed_versions', 'same_day_corrections', 'scd1_overwrites')), 0) AS rows_updated,
       0 AS rows_rejected,
       COALESCE(jsonb_object_agg(metric, n) FILTER (WHERE n > 0), '{}'::jsonb) AS details
FROM tmp_stats;
