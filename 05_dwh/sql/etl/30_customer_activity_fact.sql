-- =====================================================================
-- 05_dwh / etl / 30_customer_activity_fact.sql
-- Завантаження знімка активності клієнтів на дату as_of.
--   * customer_sk шукаємо "на дату знімка" (point-in-time lookup по SCD2):
--       as_of BETWEEN valid_from AND valid_to
--     => знімки минулих дат лишаються прив'язаними до старих версій клієнта.
--   * last_purchase_date = as_of - days_since_last_purchase (role-playing dim_date).
--   * Ідемпотентність: UNIQUE(customer_id, snapshot_date_key) + INSERT ... ON CONFLICT DO UPDATE,
--     причому UPDATE відбувається лише коли значення реально змінились.
-- =====================================================================
WITH valid AS (
    SELECT * FROM staging.stg_customers WHERE dq_errors IS NULL
),
src AS (
    SELECT s.customer_id,
           to_char(current_setting('etl.as_of_date')::date, 'YYYYMMDD')::int AS snapshot_date_key,
           CASE WHEN s.days_since_last_purchase IS NOT NULL
                THEN to_char(current_setting('etl.as_of_date')::date - s.days_since_last_purchase, 'YYYYMMDD')::int
           END                                                               AS last_purchase_date_key,
           c.customer_sk,
           k.category_sk,
           s.preferred_device, s.preferred_payment_method,
           s.total_orders, s.total_spend_usd, s.avg_order_value_usd, s.days_since_last_purchase,
           s.reviews_given, s.avg_review_score, s.returns_made, s.wishlist_items
    FROM valid s
    JOIN dwh.dim_customer c
      ON c.customer_id = s.customer_id
     AND current_setting('etl.as_of_date')::date BETWEEN c.valid_from AND c.valid_to
    JOIN dwh.dim_category k
      ON k.category_id = s.preferred_category_id
),
up AS (
    INSERT INTO dwh.customer_activity_fact AS f
        (customer_id, snapshot_date_key, last_purchase_date_key, customer_sk, category_sk,
         preferred_device, preferred_payment_method,
         total_orders, total_spend_usd, avg_order_value_usd, days_since_last_purchase,
         reviews_given, avg_review_score, returns_made, wishlist_items,
         inserted_run_id, updated_run_id)
    SELECT src.*, current_setting('etl.run_id')::bigint, current_setting('etl.run_id')::bigint
    FROM src
    ON CONFLICT (customer_id, snapshot_date_key) DO UPDATE
       SET last_purchase_date_key   = EXCLUDED.last_purchase_date_key,
           customer_sk              = EXCLUDED.customer_sk,
           category_sk              = EXCLUDED.category_sk,
           preferred_device         = EXCLUDED.preferred_device,
           preferred_payment_method = EXCLUDED.preferred_payment_method,
           total_orders             = EXCLUDED.total_orders,
           total_spend_usd          = EXCLUDED.total_spend_usd,
           avg_order_value_usd      = EXCLUDED.avg_order_value_usd,
           days_since_last_purchase = EXCLUDED.days_since_last_purchase,
           reviews_given            = EXCLUDED.reviews_given,
           avg_review_score         = EXCLUDED.avg_review_score,
           returns_made             = EXCLUDED.returns_made,
           wishlist_items           = EXCLUDED.wishlist_items,
           updated_run_id           = EXCLUDED.updated_run_id,
           updated_at               = now()
     WHERE (f.last_purchase_date_key, f.customer_sk, f.category_sk, f.preferred_device, f.preferred_payment_method,
            f.total_orders, f.total_spend_usd, f.avg_order_value_usd, f.days_since_last_purchase,
            f.reviews_given, f.avg_review_score, f.returns_made, f.wishlist_items)
           IS DISTINCT FROM
           (EXCLUDED.last_purchase_date_key, EXCLUDED.customer_sk, EXCLUDED.category_sk, EXCLUDED.preferred_device,
            EXCLUDED.preferred_payment_method, EXCLUDED.total_orders, EXCLUDED.total_spend_usd,
            EXCLUDED.avg_order_value_usd, EXCLUDED.days_since_last_purchase, EXCLUDED.reviews_given,
            EXCLUDED.avg_review_score, EXCLUDED.returns_made, EXCLUDED.wishlist_items)
    RETURNING (xmax = 0) AS is_insert
)
SELECT (SELECT COUNT(*) FROM valid)                   AS rows_read,
       COUNT(*) FILTER (WHERE is_insert)              AS rows_inserted,
       COUNT(*) FILTER (WHERE NOT is_insert)          AS rows_updated,
       0                                              AS rows_rejected,
       jsonb_build_object('not_matched_to_dims',
           (SELECT COUNT(*) FROM valid) - (SELECT COUNT(*) FROM src)) AS details
FROM up;
