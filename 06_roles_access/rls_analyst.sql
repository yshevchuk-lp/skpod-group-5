-- =====================================================================
-- 06_roles_access / rls_analyst.sql   (ОПЦІОНАЛЬНО, база customers_dwh)
-- Row-Level Security: аналітик бачить у dwh.sales_fact лише продажі клієнтів
-- з країн, дозволених йому в security.analyst_country_access.
-- Застосування:  python 07_orchestration/run_pipeline.py setup --with-rls
--
-- Важливо: materialized views у mart рахуються від імені власника,
-- тому RLS діє на прямі запити до dwh.* (наприклад, Power BI підключений до dwh).
-- =====================================================================

CREATE TABLE IF NOT EXISTS security.analyst_country_access (
    db_user  NAME         NOT NULL,     -- login-роль аналітика
    country  VARCHAR(100) NOT NULL,
    PRIMARY KEY (db_user, country)
);
GRANT USAGE ON SCHEMA security TO analyst;
GRANT SELECT ON security.analyst_country_access TO analyst;

ALTER TABLE dwh.sales_fact ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS p_sales_analyst_country ON dwh.sales_fact;
CREATE POLICY p_sales_analyst_country ON dwh.sales_fact
    FOR SELECT
    TO analyst
    USING (EXISTS (
        SELECT 1
        FROM dwh.dim_customer c
        JOIN security.analyst_country_access a ON a.country = c.country
        WHERE c.customer_sk = sales_fact.customer_sk
          AND a.db_user = current_user
    ));

-- конвеєр та адміністратор бачать і змінюють усе
DROP POLICY IF EXISTS p_sales_etl_all ON dwh.sales_fact;
CREATE POLICY p_sales_etl_all ON dwh.sales_fact TO etl_user USING (TRUE) WITH CHECK (TRUE);

DROP POLICY IF EXISTS p_sales_admin_all ON dwh.sales_fact;
CREATE POLICY p_sales_admin_all ON dwh.sales_fact TO admin USING (TRUE) WITH CHECK (TRUE);

-- Приклад (виконати вручну):
--   CREATE ROLE analyst_pl LOGIN PASSWORD '***' IN ROLE analyst;
--   INSERT INTO security.analyst_country_access VALUES ('analyst_pl', 'Poland');
