-- Топ-10 товарів за загальним доходом та їхня частка у своїй категорії
WITH product_sales AS (
    SELECT
        p.product_id,
        p.product_name,
        c.category_name,
        COUNT(o.order_id) AS total_orders,
        SUM(o.quantity) AS total_units_sold,
        ROUND(SUM(o.total_amount_usd), 2) AS total_revenue_usd
    FROM orders o
    JOIN products p ON o.product_id = p.product_id
    JOIN categories c ON p.category_id = c.category_id
    GROUP BY p.product_id, p.product_name, c.category_name
)
SELECT
    DENSE_RANK() OVER (ORDER BY total_revenue_usd DESC) AS revenue_rank,
    product_name,
    category_name,
    total_orders,
    total_units_sold,
    total_revenue_usd,
    ROUND(
        total_revenue_usd * 100.0 / SUM(total_revenue_usd) OVER (PARTITION BY category_name),
        2
    ) AS pct_of_category_revenue
FROM product_sales
ORDER BY revenue_rank
LIMIT 10;


-- Помісячний дохід, середній чек, кумулятивний дохід (Running Total) та зміна MoM % та ковзне середнє за 3 місяці
WITH monthly_metrics AS (
    SELECT
        DATE_TRUNC('month', order_date)::DATE AS order_month,
        COUNT(order_id) AS orders_count,
        ROUND(AVG(total_amount_usd), 2) AS avg_order_value_usd,
        ROUND(SUM(total_amount_usd), 2) AS monthly_revenue_usd
    FROM orders
    GROUP BY DATE_TRUNC('month', order_date)
)
SELECT
    order_month,
    orders_count,
    avg_order_value_usd,
    monthly_revenue_usd,
    ROUND(
        SUM(monthly_revenue_usd) OVER (ORDER BY order_month),
        2
    ) AS cumulative_revenue_usd,
    LAG(monthly_revenue_usd) OVER (ORDER BY order_month) AS prev_month_revenue_usd,
    ROUND(
        (monthly_revenue_usd - LAG(monthly_revenue_usd) OVER (ORDER BY order_month)) * 100.0
        / NULLIF(LAG(monthly_revenue_usd) OVER (ORDER BY order_month), 0),
        2
    ) AS mom_growth_pct,
    ROUND(
        AVG(monthly_revenue_usd) OVER (
            ORDER BY order_month
            ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ),
        2
    ) AS moving_avg_3m_usd
FROM monthly_metrics
ORDER BY order_month;


-- Топ-3 клієнти за сумою покупок у кожному рівні підписки (membership_tier)
WITH customer_spending AS (
    SELECT
        c.customer_id,
        c.country,
        c.membership_tier,
        COUNT(o.order_id) AS orders_count,
        ROUND(SUM(o.total_amount_usd), 2) AS total_spent_usd,
        ROW_NUMBER() OVER (
            PARTITION BY c.membership_tier
            ORDER BY SUM(o.total_amount_usd) DESC
        ) AS tier_rank
    FROM customers c
    JOIN orders o ON c.customer_id = o.customer_id
    GROUP BY c.customer_id, c.country, c.membership_tier
)
SELECT
    membership_tier,
    tier_rank,
    customer_id,
    country,
    orders_count,
    total_spent_usd
FROM customer_spending
WHERE tier_rank <= 3
ORDER BY membership_tier, tier_rank;