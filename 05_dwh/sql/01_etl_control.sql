-- =====================================================================
-- 05_dwh / 01_etl_control.sql
-- Службові таблиці конвеєра:
--   etl.etl_run       - один рядок на запуск конвеєра (run_id, статус, дата as_of)
--   etl.etl_log       - один рядок на КРОК запуску (скільки прочитано/вставлено/оновлено/відхилено)
--   etl.rejected_rows - карантин: рядки, що не пройшли перевірки якості (ERROR)
--                       або були автоматично виправлені (WARNING)
-- =====================================================================

CREATE TABLE IF NOT EXISTS etl.etl_run (
    run_id         BIGSERIAL PRIMARY KEY,
    pipeline_name  TEXT        NOT NULL DEFAULT 'customers_dwh',
    as_of_date     DATE        NOT NULL,                 -- бізнес-дата завантаження (для SCD2)
    status         VARCHAR(20) NOT NULL DEFAULT 'RUNNING'
                   CHECK (status IN ('RUNNING', 'SUCCESS', 'FAILED')),
    started_at     TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    finished_at    TIMESTAMPTZ,
    triggered_by   TEXT,                                 -- хто/що запустив (user, cron, airflow)
    host           TEXT,
    args           JSONB,                                -- параметри запуску
    error_message  TEXT
);

CREATE TABLE IF NOT EXISTS etl.etl_log (
    log_id         BIGSERIAL PRIMARY KEY,
    run_id         BIGINT      NOT NULL REFERENCES etl.etl_run(run_id),
    step_order     INT         NOT NULL,
    step_name      TEXT        NOT NULL,
    status         VARCHAR(20) NOT NULL
                   CHECK (status IN ('RUNNING', 'SUCCESS', 'FAILED', 'SKIPPED')),
    started_at     TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    finished_at    TIMESTAMPTZ,
    rows_read      BIGINT,
    rows_inserted  BIGINT,
    rows_updated   BIGINT,
    rows_rejected  BIGINT,
    details        JSONB,
    error_message  TEXT,
    UNIQUE (run_id, step_name)
);
CREATE INDEX IF NOT EXISTS idx_etl_log_run ON etl.etl_log(run_id);

CREATE TABLE IF NOT EXISTS etl.rejected_rows (
    reject_id      BIGSERIAL PRIMARY KEY,
    run_id         BIGINT      NOT NULL REFERENCES etl.etl_run(run_id),
    source_table   TEXT        NOT NULL,                 -- stg_orders, stg_customers, ...
    natural_key    TEXT,                                 -- order_id / customer_id / product_id
    severity       VARCHAR(10) NOT NULL CHECK (severity IN ('ERROR', 'WARNING')),
    reason         TEXT        NOT NULL,
    raw_row        JSONB,                                -- рядок як він прийшов з джерела
    rejected_at    TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS idx_rejected_rows_run ON etl.rejected_rows(run_id);

COMMENT ON TABLE etl.etl_run       IS 'Журнал запусків конвеєра';
COMMENT ON TABLE etl.etl_log       IS 'Журнал кроків кожного запуску (etl_log)';
COMMENT ON TABLE etl.rejected_rows IS 'Карантин: ERROR - рядок не завантажено, WARNING - завантажено з виправленням';
