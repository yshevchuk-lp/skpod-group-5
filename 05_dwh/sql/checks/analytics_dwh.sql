-- =====================================================================
-- 05_dwh / checks / analytics_dwh.sql   (база customers_dwh)
-- Запити для перевірки та демонстрації роботи сховища.
-- =====================================================================

-- 1. Історія SCD2: клієнти, у яких є кілька версій
SELECT customer_id, customer_sk, country, membership_tier, newsletter_subscribed, churned,
       valid_from, valid_to, is_current
FROM dwh.dim_customer
WHERE customer_id IN (SELECT customer_id FROM dwh.dim_customer GROUP BY 1 HAVING COUNT(*) > 1)
ORDER BY customer_id, valid_from;

-- 2. Point-in-time: замовлення, прив'язані до СТАРОЇ версії клієнта (рівень на момент замовлення vs зараз)
SELECT s.order_id, s.order_date, s.customer_id, s.membership_tier AS tier_at_order, cur.membership_tier AS tier_now
FROM dwh.v_sales s
JOIN dwh.dim_customer cur ON cur.customer_id = s.customer_id AND cur.is_current
WHERE s.membership_tier <> cur.membership_tier
ORDER BY s.order_date DESC
LIMIT 10;

-- 3. Виручка по роках і країнах (з вітринного view), частка і ранг країни у році
SELECT year, country, SUM(total_amount_usd) AS revenue_usd,
       ROUND(100.0 * SUM(total_amount_usd) / SUM(SUM(total_amount_usd)) OVER (PARTITION BY year), 1) AS share_pct,
       RANK() OVER (PARTITION BY year ORDER BY SUM(total_amount_usd) DESC) AS rank_in_year
FROM dwh.v_sales WHERE is_revenue AND year = 2025
GROUP BY year, country ORDER BY rank_in_year LIMIT 10;

-- 4. Звірка вітрини з фактом (різниця має бути 0)
SELECT (SELECT SUM(revenue_usd) FROM mart.mv_revenue_monthly)
     - (SELECT SUM(total_amount_usd) FROM dwh.v_sales WHERE is_revenue) AS diff_mart_vs_fact;

-- 5. Звірка OLTP ↔ DWH (виконати в обох базах і порівняти кількість і суму):
--    OLTP:  SELECT COUNT(*), SUM(total_amount_usd) FROM orders;
SELECT COUNT(*) AS orders, SUM(total_amount_usd) AS total_usd FROM dwh.sales_fact;

-- 6. Журнал запусків і карантин
SELECT * FROM mart.v_etl_runs ORDER BY run_id DESC LIMIT 5;
SELECT severity, left(reason, 80) AS reason, COUNT(*) AS n
FROM etl.rejected_rows GROUP BY 1, 2 ORDER BY n DESC LIMIT 10;
