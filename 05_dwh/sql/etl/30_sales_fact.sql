-- =====================================================================
-- 05_dwh / etl / 30_sales_fact.sql
-- Завантаження факту продажів.
--   * customer_sk шукаємо "на дату замовлення" (point-in-time lookup по SCD2):
--       order_date BETWEEN valid_from AND valid_to
--     => старі замовлення лишаються прив'язаними до старої версії клієнта.
--   * Ідемпотентність: UNIQUE(order_id) + INSERT ... ON CONFLICT DO UPDATE,
--     причому UPDATE відбувається лише коли значення реально змінились.
-- =====================================================================
WITH valid AS (
    SELECT * FROM staging.stg_orders WHERE dq_errors IS NULL
),
src AS (
    SELECT o.order_id,
           to_char(o.order_date, 'YYYYMMDD')::int    AS order_date_key,
           to_char(o.delivery_date, 'YYYYMMDD')::int AS delivery_date_key,
           c.customer_sk,
           p.product_sk,
           o.order_status, o.payment_method, o.device_used, o.returned, o.is_repeat_customer,
           o.quantity, o.unit_price_usd, o.subtotal_usd, o.discount_pct, o.discount_amount_usd,
           o.shipping_fee_usd, o.tax_amount_usd, o.total_amount_usd, o.customer_rating,
           o.delivery_days, o.session_duration_minutes, o.pages_viewed_before_purchase
    FROM valid o
    JOIN dwh.dim_customer c
      ON c.customer_id = o.customer_id
     AND o.order_date BETWEEN c.valid_from AND c.valid_to
    JOIN dwh.dim_product p
      ON p.product_id = o.product_id
),
up AS (
    INSERT INTO dwh.sales_fact AS f
        (order_id, order_date_key, delivery_date_key, customer_sk, product_sk,
         order_status, payment_method, device_used, returned, is_repeat_customer,
         quantity, unit_price_usd, subtotal_usd, discount_pct, discount_amount_usd,
         shipping_fee_usd, tax_amount_usd, total_amount_usd, customer_rating,
         delivery_days, session_duration_minutes, pages_viewed_before_purchase,
         inserted_run_id, updated_run_id)
    SELECT src.*, current_setting('etl.run_id')::bigint, current_setting('etl.run_id')::bigint
    FROM src
    ON CONFLICT (order_id) DO UPDATE
       SET order_date_key = EXCLUDED.order_date_key,
           delivery_date_key = EXCLUDED.delivery_date_key,
           customer_sk = EXCLUDED.customer_sk,
           product_sk = EXCLUDED.product_sk,
           order_status = EXCLUDED.order_status,
           payment_method = EXCLUDED.payment_method,
           device_used = EXCLUDED.device_used,
           returned = EXCLUDED.returned,
           is_repeat_customer = EXCLUDED.is_repeat_customer,
           quantity = EXCLUDED.quantity,
           unit_price_usd = EXCLUDED.unit_price_usd,
           subtotal_usd = EXCLUDED.subtotal_usd,
           discount_pct = EXCLUDED.discount_pct,
           discount_amount_usd = EXCLUDED.discount_amount_usd,
           shipping_fee_usd = EXCLUDED.shipping_fee_usd,
           tax_amount_usd = EXCLUDED.tax_amount_usd,
           total_amount_usd = EXCLUDED.total_amount_usd,
           customer_rating = EXCLUDED.customer_rating,
           delivery_days = EXCLUDED.delivery_days,
           session_duration_minutes = EXCLUDED.session_duration_minutes,
           pages_viewed_before_purchase = EXCLUDED.pages_viewed_before_purchase,
           updated_run_id = EXCLUDED.updated_run_id,
           updated_at = now()
     WHERE (f.order_date_key, f.delivery_date_key, f.customer_sk, f.product_sk, f.order_status,
            f.payment_method, f.device_used, f.returned, f.is_repeat_customer, f.quantity,
            f.unit_price_usd, f.subtotal_usd, f.discount_pct, f.discount_amount_usd,
            f.shipping_fee_usd, f.tax_amount_usd, f.total_amount_usd, f.customer_rating,
            f.delivery_days, f.session_duration_minutes, f.pages_viewed_before_purchase)
           IS DISTINCT FROM
           (EXCLUDED.order_date_key, EXCLUDED.delivery_date_key, EXCLUDED.customer_sk, EXCLUDED.product_sk,
            EXCLUDED.order_status, EXCLUDED.payment_method, EXCLUDED.device_used, EXCLUDED.returned,
            EXCLUDED.is_repeat_customer, EXCLUDED.quantity, EXCLUDED.unit_price_usd, EXCLUDED.subtotal_usd,
            EXCLUDED.discount_pct, EXCLUDED.discount_amount_usd, EXCLUDED.shipping_fee_usd,
            EXCLUDED.tax_amount_usd, EXCLUDED.total_amount_usd, EXCLUDED.customer_rating,
            EXCLUDED.delivery_days, EXCLUDED.session_duration_minutes, EXCLUDED.pages_viewed_before_purchase)
    RETURNING (xmax = 0) AS is_insert
)
SELECT (SELECT COUNT(*) FROM valid)                   AS rows_read,
       COUNT(*) FILTER (WHERE is_insert)              AS rows_inserted,
       COUNT(*) FILTER (WHERE NOT is_insert)          AS rows_updated,
       0                                              AS rows_rejected,
       jsonb_build_object('not_matched_to_dims',
           (SELECT COUNT(*) FROM valid) - (SELECT COUNT(*) FROM src)) AS details
FROM up;
