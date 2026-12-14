SELECT 'categories' AS table_name, COUNT(*) AS row_count FROM categories
UNION ALL SELECT 'products', COUNT(*) FROM products
UNION ALL SELECT 'customers', COUNT(*) FROM customers
UNION ALL SELECT 'orders', COUNT(*) FROM orders;

SELECT
    COUNT(*) AS total_orders,
    COUNT(*) FILTER (WHERE customer_rating IS NULL) AS null_ratings,
    COUNT(*) FILTER (WHERE delivery_date IS NULL) AS null_delivery_dates,
    COUNT(*) FILTER (WHERE delivery_days IS NULL) AS null_delivery_days,
    COUNT(*) FILTER (WHERE total_amount_usd IS NULL) AS null_totals
FROM orders;

SELECT order_id, COUNT(*) FROM orders GROUP BY order_id HAVING COUNT(*) > 1;
SELECT customer_id, COUNT(*) FROM customers GROUP BY customer_id HAVING COUNT(*) > 1;

SELECT
    MIN(order_date) AS min_date,
    MAX(order_date) AS max_date,
    MIN(unit_price_usd) AS min_price,
    MAX(unit_price_usd) AS max_price,
    MIN(quantity) AS min_qty,
    MAX(quantity) AS max_qty,
    MIN(total_amount_usd) AS min_total,
    MAX(total_amount_usd) AS max_total
FROM orders;
