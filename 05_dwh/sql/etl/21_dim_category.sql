-- =====================================================================
-- 05_dwh / etl / 21_dim_category.sql
-- dim_category = SCD Type 1 (атрибути перезаписуються).
-- Ієрархія категорій розгортається рекурсивним CTE -> category_path, category_level.
-- Ідемпотентно: INSERT ... ON CONFLICT (category_id) DO UPDATE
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
up AS (
    INSERT INTO dwh.dim_category AS d
        (category_id, category_name, parent_category_id, top_category_name,
         category_level, category_path, inserted_run_id, updated_run_id)
    SELECT category_id, category_name, parent_category_id, top_category_name,
           category_level, category_path,
           current_setting('etl.run_id')::bigint, current_setting('etl.run_id')::bigint
    FROM cat_tree
    ON CONFLICT (category_id) DO UPDATE
       SET category_name      = EXCLUDED.category_name,
           parent_category_id = EXCLUDED.parent_category_id,
           top_category_name = EXCLUDED.top_category_name,
           category_level    = EXCLUDED.category_level,
           category_path     = EXCLUDED.category_path,
           updated_run_id    = EXCLUDED.updated_run_id,
           updated_at        = now()
     WHERE (d.category_name, d.parent_category_id, d.top_category_name, d.category_level, d.category_path)
           IS DISTINCT FROM
           (EXCLUDED.category_name, EXCLUDED.parent_category_id, EXCLUDED.top_category_name,
            EXCLUDED.category_level, EXCLUDED.category_path)
    RETURNING (xmax = 0) AS is_insert
)
SELECT (SELECT COUNT(*) FROM cat_tree)               AS rows_read,
       COUNT(*) FILTER (WHERE is_insert)             AS rows_inserted,
       COUNT(*) FILTER (WHERE NOT is_insert)         AS rows_updated,
       0                                             AS rows_rejected
FROM up;
