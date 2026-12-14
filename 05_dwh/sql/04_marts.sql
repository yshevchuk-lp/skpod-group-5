-- =====================================================================
-- 05_dwh / 04_marts.sql
-- Семантичний шар + вітрини для Power BI.
-- Вітрини - похідні дані, тому при setup їх перестворюємо (DROP + CREATE),
-- а під час кожного запуску конвеєра оновлюємо функцією mart.refresh_all().
-- =====================================================================

DROP MATERIALIZED VIEW IF EXISTS mart.mv_revenue_monthly;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_top_customers;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_top_products;
DROP MATERIALIZED VIEW IF EXISTS mart.mv_sales_by_category;

-- ---------- Семантичний view: факт + всі виміри ----------------------
-- Виручка (is_revenue) = усі замовлення, крім скасованих і повернених.
CREATE OR REPLACE VIEW dwh.v_sales AS
SELECT
    f.order_id,
    d.full_date            AS order_date,
    d.year, d.quarter, d.month, d.month_name, d.year_month,
    c.customer_id,
    c.customer_sk,
    c.country,
    c.membership_tier,                                  -- значення на момент замовлення (SCD2)
    c.age_group,
    c.gender,
    p.product_id,
    p.product_name,
    p.category_name,
    p.top_category_name,
    p.category_path,
    f.order_status,
    f.payment_method,
    f.device_used,
    f.returned,
    f.quantity,
    f.unit_price_usd,
    f.discount_amount_usd,
    f.total_amount_usd,
    f.customer_rating,
    f.delivery_days,
    NOT (COALESCE(f.order_status, '') ILIKE 'cancel%' OR COALESCE(f.returned, FALSE)) AS is_revenue
FROM dwh.sales_fact  f
JOIN dwh.dim_date     d ON d.date_key    = f.order_date_key
JOIN dwh.dim_customer c ON c.customer_sk = f.customer_sk
JOIN dwh.dim_product  p ON p.product_sk  = f.product_sk;

-- ---------- 1. Дохід по місяцях + MoM / YoY / кумулятив ------------
CREATE MATERIALIZED VIEW mart.mv_revenue_monthly AS
WITH m AS (
    SELECT year, month, year_month,
           COUNT(*)                         AS orders_cnt,
           COUNT(DISTINCT customer_id)      AS customers_cnt,
           SUM(total_amount_usd)            AS revenue_usd,
           ROUND(AVG(total_amount_usd), 2)  AS avg_check_usd
    FROM dwh.v_sales
    WHERE is_revenue
    GROUP BY year, month, year_month
)
SELECT m.*,
       LAG(revenue_usd) OVER (ORDER BY year, month)                          AS prev_month_revenue_usd,
       ROUND(100.0 * (revenue_usd - LAG(revenue_usd) OVER (ORDER BY year, month))
             / NULLIF(LAG(revenue_usd) OVER (ORDER BY year, month), 0), 2)   AS mom_pct,
       LAG(revenue_usd) OVER (PARTITION BY month ORDER BY year)              AS same_month_prev_year_usd,
       ROUND(100.0 * (revenue_usd - LAG(revenue_usd) OVER (PARTITION BY month ORDER BY year))
             / NULLIF(LAG(revenue_usd) OVER (PARTITION BY month ORDER BY year), 0), 2) AS yoy_pct,
       SUM(revenue_usd) OVER (ORDER BY year, month)                          AS cumulative_revenue_usd
FROM m
ORDER BY year, month;

-- ---------- 2. Топ клієнтів (поточні атрибути) -----------------------
CREATE MATERIALIZED VIEW mart.mv_top_customers AS
SELECT s.customer_id,
       cur.country, cur.membership_tier, cur.age_group,
       COUNT(*)                     AS orders_cnt,
       SUM(s.total_amount_usd)      AS revenue_usd,
       MIN(s.order_date)            AS first_order_date,
       MAX(s.order_date)            AS last_order_date,
       DENSE_RANK() OVER (ORDER BY SUM(s.total_amount_usd) DESC) AS revenue_rank
FROM dwh.v_sales s
JOIN dwh.dim_customer cur ON cur.customer_id = s.customer_id AND cur.is_current
WHERE s.is_revenue
GROUP BY s.customer_id, cur.country, cur.membership_tier, cur.age_group;

-- ---------- 3. Топ товарів (загальний і в межах категорії) -----------
CREATE MATERIALIZED VIEW mart.mv_top_products AS
SELECT product_id, product_name, category_name, top_category_name, category_path,
       SUM(quantity)            AS units_sold,
       SUM(total_amount_usd)    AS revenue_usd,
       DENSE_RANK() OVER (ORDER BY SUM(total_amount_usd) DESC)                              AS revenue_rank,
       DENSE_RANK() OVER (PARTITION BY category_name ORDER BY SUM(total_amount_usd) DESC)   AS rank_in_category
FROM dwh.v_sales
WHERE is_revenue
GROUP BY product_id, product_name, category_name, top_category_name, category_path;

-- ---------- 4. Продажі за категоріями з підсумками (ROLLUP) ----------
CREATE MATERIALIZED VIEW mart.mv_sales_by_category AS
SELECT CASE WHEN GROUPING(top_category_name) = 1 THEN '== ALL ==' ELSE top_category_name END AS top_category_name,
       CASE WHEN GROUPING(category_name)     = 1 THEN '-- subtotal --' ELSE category_name END AS category_name,
       year,
       COUNT(*)               AS orders_cnt,
       SUM(total_amount_usd)  AS revenue_usd,
       GROUPING(top_category_name, category_name) AS grouping_level   -- 0 деталь, 1 підсумок, 3 загальний
FROM dwh.v_sales
WHERE is_revenue
GROUP BY year, ROLLUP (top_category_name, category_name);

-- ---------- 5. Моніторинг конвеєра (для BI / захисту) ----------------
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
