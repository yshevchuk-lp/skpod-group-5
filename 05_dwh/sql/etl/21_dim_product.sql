-- =====================================================================
-- 05_dwh / etl / 21_dim_product.sql
-- dim_product = SCD Type 1 (атрибути перезаписуються).
-- Ієрархія категорій розгортається рекурсивним CTE -> category_path, category_level.
-- Ідемпотентно: INSERT ... ON CONFLICT (product_id) DO UPDATE
--               оновлюємо лише якщо щось реально змінилось (IS DISTINCT FROM).
-- =====================================================================
WITH RECURSIVE cat_tree AS (
    SELECT category_id, category_name, parent_category_id,
           1                    AS category_level,
           category_name::text  AS category_path,
           category_name        AS top_category_name
    FROM staging.stg_categories
    WHERE parent_category_id IS NULL AND dq_errors IS NULL
    UNION ALL
    SELECT c.category_id, c.category_name, c.parent_category_id,
           t.category_level + 1,
           t.category_path || ' > ' || c.category_name,
           t.top_category_name
    FROM staging.stg_categories c
    JOIN cat_tree t ON c.parent_category_id = t.category_id
    WHERE c.dq_errors IS NULL
),
src AS (
    SELECT p.product_id, p.product_name, p.category_id,
           t.category_name, t.top_category_name, t.category_level, t.category_path,
           p.base_price_usd
    FROM staging.stg_products p
    JOIN cat_tree t ON t.category_id = p.category_id
    WHERE p.dq_errors IS NULL
),
up AS (
    INSERT INTO dwh.dim_product AS d
        (product_id, product_name, category_id, category_name, top_category_name,
         category_level, category_path, base_price_usd, inserted_run_id, updated_run_id)
    SELECT product_id, product_name, category_id, category_name, top_category_name,
           category_level, category_path, base_price_usd,
           current_setting('etl.run_id')::bigint, current_setting('etl.run_id')::bigint
    FROM src
    ON CONFLICT (product_id) DO UPDATE
       SET product_name      = EXCLUDED.product_name,
           category_id       = EXCLUDED.category_id,
           category_name     = EXCLUDED.category_name,
           top_category_name = EXCLUDED.top_category_name,
           category_level    = EXCLUDED.category_level,
           category_path     = EXCLUDED.category_path,
           base_price_usd    = EXCLUDED.base_price_usd,
           updated_run_id    = EXCLUDED.updated_run_id,
           updated_at        = now()
     WHERE (d.product_name, d.category_id, d.category_name, d.top_category_name,
            d.category_level, d.category_path, d.base_price_usd)
           IS DISTINCT FROM
           (EXCLUDED.product_name, EXCLUDED.category_id, EXCLUDED.category_name, EXCLUDED.top_category_name,
            EXCLUDED.category_level, EXCLUDED.category_path, EXCLUDED.base_price_usd)
    RETURNING (xmax = 0) AS is_insert
)
SELECT (SELECT COUNT(*) FROM src)                    AS rows_read,
       COUNT(*) FILTER (WHERE is_insert)             AS rows_inserted,
       COUNT(*) FILTER (WHERE NOT is_insert)         AS rows_updated,
       0                                             AS rows_rejected
FROM up;
