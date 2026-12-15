-- Звіт по продажах у розрізі року та батьківської категорії з проміжними й загальним підсумками
SELECT
    CASE
        WHEN GROUPING(EXTRACT(YEAR FROM o.order_date)) = 1 THEN 'УСЬОГО ЗА ВСІ РОКИ'
        ELSE EXTRACT(YEAR FROM o.order_date)::TEXT
    END AS order_year,
    CASE
        WHEN GROUPING(parent_cat.category_name) = 1 THEN 'Усього за рік'
        ELSE parent_cat.category_name
    END AS parent_category,
    COUNT(o.order_id) AS total_orders,
    SUM(o.quantity) AS total_units,
    ROUND(AVG(o.total_amount_usd), 2) AS avg_check_usd,
    ROUND(SUM(o.total_amount_usd), 2) AS total_revenue_usd
FROM orders o
JOIN products p ON o.product_id = p.product_id
JOIN categories child_cat ON p.category_id = child_cat.category_id
JOIN categories parent_cat ON child_cat.parent_category_id = parent_cat.category_id
GROUP BY ROLLUP (
    EXTRACT(YEAR FROM o.order_date),
    parent_cat.category_name
)
ORDER BY
    GROUPING(EXTRACT(YEAR FROM o.order_date)),
    EXTRACT(YEAR FROM o.order_date),
    GROUPING(parent_cat.category_name),
    total_revenue_usd DESC;