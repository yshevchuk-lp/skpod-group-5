-- =====================================================================
-- 05_dwh / 00_schemas.sql
-- Шари сховища (база customers_dwh):
--   staging  - "сирі" копії таблиць OLTP на час одного запуску (truncate + load)
--   dwh      - Star Schema: dim_date, dim_category, dim_customer (SCD2), customer_activity_fact
--   mart     - вітрини для Power BI (materialized views), оновлюються в кінці конвеєра
--   etl      - службові таблиці: etl_run, etl_log, rejected_rows
--   security - довідник доступу для Row-Level Security (опціонально)
-- Скрипт ідемпотентний: можна запускати скільки завгодно разів.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS dwh;
CREATE SCHEMA IF NOT EXISTS mart;
CREATE SCHEMA IF NOT EXISTS etl;
CREATE SCHEMA IF NOT EXISTS security;

COMMENT ON SCHEMA staging  IS 'Landing zone: копія OLTP на момент запуску, перезаписується кожного разу';
COMMENT ON SCHEMA dwh      IS 'Star Schema (факти + виміри)';
COMMENT ON SCHEMA mart     IS 'Вітрини для BI (materialized views)';
COMMENT ON SCHEMA etl      IS 'Журнал запусків, кроків та карантин брудних рядків';
COMMENT ON SCHEMA security IS 'Довідники для Row-Level Security';
