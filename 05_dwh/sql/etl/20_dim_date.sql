-- =====================================================================
-- 05_dwh / etl / 20_dim_date.sql
-- Календар повними роками: від найранішої дати (реєстрація або дата останньої
-- покупки = as_of - days_since_last_purchase) до кінця року дати знімка.
-- Ідемпотентно: ON CONFLICT DO NOTHING.
-- =====================================================================
WITH src AS (
    SELECT MIN(LEAST(registration_date,
                     current_setting('etl.as_of_date')::date - COALESCE(days_since_last_purchase, 0))) AS d_min,
           current_setting('etl.as_of_date')::date AS d_max
    FROM staging.stg_customers
    WHERE dq_errors IS NULL
    UNION ALL
    -- вже наявний календар (щоб не було "дірок" між роками)
    SELECT MIN(full_date), MAX(full_date) FROM dwh.dim_date
),
bounds AS (
    SELECT date_trunc('year', MIN(d_min))::date AS d_from,
           (date_trunc('year', MAX(d_max)) + INTERVAL '1 year - 1 day')::date AS d_to
    FROM src
),
days AS (
    SELECT g::date AS d
    FROM bounds, generate_series(bounds.d_from, bounds.d_to, INTERVAL '1 day') AS g
),
ins AS (
    INSERT INTO dwh.dim_date (date_key, full_date, year, quarter, month, month_name, year_month,
                              week_of_year, day_of_month, day_of_week, day_name, is_weekend)
    SELECT to_char(d, 'YYYYMMDD')::int,
           d,
           EXTRACT(YEAR    FROM d)::int,
           EXTRACT(QUARTER FROM d)::int,
           EXTRACT(MONTH   FROM d)::int,
           trim(to_char(d, 'Month')),
           to_char(d, 'YYYY-MM'),
           EXTRACT(WEEK    FROM d)::int,
           EXTRACT(DAY     FROM d)::int,
           EXTRACT(ISODOW  FROM d)::int,
           trim(to_char(d, 'Day')),
           EXTRACT(ISODOW  FROM d) IN (6, 7)
    FROM days
    ON CONFLICT (date_key) DO NOTHING
    RETURNING 1
)
SELECT (SELECT COUNT(*) FROM days) AS rows_read,
       (SELECT COUNT(*) FROM ins)  AS rows_inserted,
       0                           AS rows_updated,
       0                           AS rows_rejected;
