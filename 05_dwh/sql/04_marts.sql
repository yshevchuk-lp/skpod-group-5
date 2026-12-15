-- =====================================================================
-- 05_dwh / 04_marts.sql
-- Семантичний шар + вітрини для Power BI.
-- Вітрини - похідні дані, тому при setup їх перестворюємо (DROP + CREATE),
-- а під час кожного запуску конвеєра оновлюємо функцією mart.refresh_all().
-- Вітрини беруть лише ОСТАННІЙ знімок (is_latest_snapshot), щоб не
-- додавати накопичувальні показники клієнта (витрати, замовлення) кілька разів.
-- =====================================================================

DROP MATERIALIZED VIEW IF EXISTS mart.mv_cohort_monthly;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_top_customers;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_top_categories;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_spend_by_category;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_segments_cube;

-- ---------- Семантичний view: факт + усі виміри ----------------------
CREATE OR REPLACE VIEW dwh.v_customer_activity AS
SELECT
    f.customer_id,
    sd.full_date                                  AS snapshot_date,
    f.snapshot_date_key,
    (f.snapshot_date_key = MAX(f.snapshot_date_key) OVER ()) AS is_latest_snapshot,
    lp.full_date                                  AS last_purchase_date,
    c.customer_sk,
    c.country,
    c.membership_tier,                            -- значення на дату знімка (SCD2)
    c.newsletter_subscribed,
    c.churned,
    c.age, c.age_group, c.gender,
    c.acquisition_channel,
    c.registration_date,
    EXTRACT(YEAR FROM c.registration_date)::int   AS registration_year,
    EXTRACT(MONTH FROM c.registration_date)::int  AS registration_month,
    to_char(c.registration_date, 'YYYY-MM')       AS registration_year_month,
    (sd.full_date - c.registration_date)          AS tenure_days,
    k.category_id, k.category_name, k.top_category_name, k.category_path,
    f.preferred_device,
    f.preferred_payment_method,
    f.total_orders,
    f.total_spend_usd,
    f.avg_order_value_usd,
    f.days_since_last_purchase,
    f.reviews_given,
    f.avg_review_score,
    f.returns_made,
    f.wishlist_items,
    ROUND(100.0 * f.returns_made / NULLIF(f.total_orders, 0), 2) AS return_rate_pct
FROM dwh.customer_activity_fact f
JOIN dwh.dim_date      sd ON sd.date_key    = f.snapshot_date_key
LEFT JOIN dwh.dim_date lp ON lp.date_key    = f.last_purchase_date_key
JOIN dwh.dim_customer  c  ON c.customer_sk  = f.customer_sk
JOIN dwh.dim_category  k  ON k.category_sk  = f.category_sk;

-- ---------- 1. Когорти реєстрацій по місяцях + MoM / YoY / кумулятив --
-- Календарний ряд місяців (generate_series), щоб MoM/YoY порівнювали саме
-- попередній календарний місяць/рік, а не "попередній наявний".
CREATE MATERIALIZED VIEW mart.mv_cohort_monthly AS
WITH bounds AS (
    SELECT date_trunc('month', MIN(registration_date))::date AS m_from,
           date_trunc('month', MAX(registration_date))::date AS m_to
    FROM dwh.v_customer_activity WHERE is_latest_snapshot
),
spine AS (
    SELECT g::date AS month_start
    FROM bounds, generate_series(bounds.m_from, bounds.m_to, INTERVAL '1 month') g
),
agg AS (
    SELECT date_trunc('month', registration_date)::date AS month_start,
           COUNT(*)                                     AS new_customers,
           COUNT(*) FILTER (WHERE NOT churned)          AS active_customers,
           COUNT(*) FILTER (WHERE churned)              AS churned_customers,
           SUM(total_spend_usd)                         AS lifetime_spend_usd
    FROM dwh.v_customer_activity
    WHERE is_latest_snapshot
    GROUP BY 1
),
m AS (
    SELECT s.month_start,
           EXTRACT(YEAR  FROM s.month_start)::int   AS year,
           EXTRACT(MONTH FROM s.month_start)::int   AS month,
           to_char(s.month_start, 'YYYY-MM')        AS year_month,
           COALESCE(a.new_customers, 0)             AS new_customers,
           COALESCE(a.active_customers, 0)          AS active_customers,
           COALESCE(a.churned_customers, 0)         AS churned_customers,
           COALESCE(a.lifetime_spend_usd, 0)        AS lifetime_spend_usd
    FROM spine s LEFT JOIN agg a USING (month_start)
)
SELECT m.*,
       LAG(new_customers, 1)  OVER (ORDER BY month_start)                       AS prev_month_new_customers,
       ROUND(100.0 * (new_customers - LAG(new_customers, 1) OVER (ORDER BY month_start))
             / NULLIF(LAG(new_customers, 1) OVER (ORDER BY month_start), 0), 2) AS mom_pct,
       LAG(new_customers, 12) OVER (ORDER BY month_start)                       AS same_month_prev_year_new_customers,
       ROUND(100.0 * (new_customers - LAG(new_customers, 12) OVER (ORDER BY month_start))
             / NULLIF(LAG(new_customers, 12) OVER (ORDER BY month_start), 0), 2) AS yoy_pct,
       SUM(new_customers)      OVER (ORDER BY month_start)                      AS cumulative_customers,
       SUM(lifetime_spend_usd) OVER (ORDER BY month_start)                      AS cumulative_spend_usd
FROM m
ORDER BY month_start;

-- ---------- 2. Топ клієнтів за витратами -----------------------------
CREATE MATERIALIZED VIEW mart.mv_top_customers AS
SELECT customer_id, country, membership_tier, age_group, category_name AS preferred_category,
       total_orders, total_spend_usd, avg_order_value_usd, days_since_last_purchase, churned,
       DENSE_RANK() OVER (ORDER BY total_spend_usd DESC)                       AS spend_rank,
       DENSE_RANK() OVER (PARTITION BY country ORDER BY total_spend_usd DESC)  AS rank_in_country
FROM dwh.v_customer_activity
WHERE is_latest_snapshot;

-- ---------- 3. Топ категорій (загальний і в межах групи) -------------
CREATE MATERIALIZED VIEW mart.mv_top_categories AS
SELECT category_id, category_name, top_category_name, category_path,
       COUNT(*)                          AS customers_cnt,
       SUM(total_orders)                 AS orders_cnt,
       SUM(total_spend_usd)              AS spend_usd,
       ROUND(AVG(total_spend_usd), 2)    AS avg_spend_per_customer_usd,
       DENSE_RANK() OVER (ORDER BY SUM(total_spend_usd) DESC)                            AS spend_rank,
       DENSE_RANK() OVER (PARTITION BY top_category_name ORDER BY SUM(total_spend_usd) DESC) AS rank_in_top_category
FROM dwh.v_customer_activity
WHERE is_latest_snapshot
GROUP BY category_id, category_name, top_category_name, category_path;

-- ---------- 4. Витрати за категоріями з підсумками (ROLLUP) ----------
CREATE MATERIALIZED VIEW mart.mv_spend_by_category AS
SELECT CASE WHEN GROUPING(top_category_name) = 1 THEN '== ALL ==' ELSE top_category_name END AS top_category_name,
       CASE WHEN GROUPING(category_name)     = 1 THEN '-- subtotal --' ELSE category_name END AS category_name,
       COUNT(*)               AS customers_cnt,
       SUM(total_orders)      AS orders_cnt,
       SUM(total_spend_usd)   AS spend_usd,
       GROUPING(top_category_name, category_name) AS grouping_level   -- 0 деталь, 1 підсумок групи, 3 загальний
FROM dwh.v_customer_activity
WHERE is_latest_snapshot
GROUP BY ROLLUP (top_category_name, category_name);

-- ---------- 5. Сегменти: рівень лояльності x канал залучення (CUBE) --
CREATE MATERIALIZED VIEW mart.mv_segments_cube AS
SELECT CASE WHEN GROUPING(membership_tier)     = 1 THEN '== ALL ==' ELSE membership_tier END     AS membership_tier,
       CASE WHEN GROUPING(acquisition_channel) = 1 THEN '== ALL ==' ELSE acquisition_channel END AS acquisition_channel,
       COUNT(*)                                   AS customers_cnt,
       SUM(total_spend_usd)                       AS spend_usd,
       ROUND(AVG(total_spend_usd), 2)             AS avg_spend_usd,
       COUNT(*) FILTER (WHERE churned)            AS churned_cnt,
       ROUND(100.0 * COUNT(*) FILTER (WHERE churned) / NULLIF(COUNT(*), 0), 2) AS churn_rate_pct,
       GROUPING(membership_tier, acquisition_channel) AS grouping_level  -- 0 деталь, 1/2 зріз, 3 загальний
FROM dwh.v_customer_activity
WHERE is_latest_snapshot
GROUP BY CUBE (membership_tier, acquisition_channel);

-- ---------- 6. Моніторинг конвеєра (для BI / захисту) ----------------
CREATE OR REPLACE VIEW mart.v_etl_runs AS
SELECT r.run_id, r.as_of_date, r.status, r.triggered_by,
       r.started_at, r.finished_at,
       ROUND(EXTRACT(EPOCH FROM (r.finished_at - r.started_at))::numeric, 1) AS duration_sec,
       COALESCE(SUM(l.rows_inserted), 0) AS rows_inserted,
       COALESCE(SUM(l.rows_updated), 0)  AS rows_updated,
       COALESCE(SUM(l.rows_rejected), 0) AS rows_rejected,
       r.error_message
FROM etl.etl_run r
LEFT JOIN etl.etl_log l ON l.run_id = r.run_id
GROUP BY r.run_id;

-- ---------- Функція оновлення вітрин ---------------------------------
-- SECURITY DEFINER: etl_user може оновити вітрини, не будучи їх власником
-- (REFRESH MATERIALIZED VIEW вимагає прав власника).
CREATE OR REPLACE FUNCTION mart.refresh_all()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    r RECORD;
    n INTEGER := 0;
BEGIN
    FOR r IN SELECT schemaname, matviewname FROM pg_matviews
             WHERE schemaname = 'mart' ORDER BY matviewname
    LOOP
        EXECUTE format('REFRESH MATERIALIZED VIEW %I.%I', r.schemaname, r.matviewname);
        n := n + 1;
    END LOOP;
    RETURN n;
END;
$$;
REVOKE ALL ON FUNCTION mart.refresh_all() FROM PUBLIC;
