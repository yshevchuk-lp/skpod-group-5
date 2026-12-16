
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
