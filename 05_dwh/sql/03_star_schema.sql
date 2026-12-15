-- =====================================================================
-- 05_dwh / 03_star_schema.sql
-- Star Schema (періодичний знімок клієнтської активності):
--
--                          dim_date  (snapshot_date_key)
--                             |
--   dim_customer ---- customer_activity_fact ---- dim_category
--      (SCD2)                 |                      (SCD1, ієрархія)
--                          dim_date  (last_purchase_date_key, role-playing)
--
-- Зерно факту: 1 рядок = 1 клієнт на дату знімка (customer_id + snapshot_date).
-- Кожен запуск конвеєра з новою --as-of додає новий знімок, тож метрики клієнтів
-- (витрати, замовлення, повернення) мають історію, а SCD2 зберігає історію атрибутів.
-- =====================================================================

-- ---------- dim_date ------------------------------------------------
CREATE TABLE IF NOT EXISTS dwh.dim_date (
    date_key       INT PRIMARY KEY,              -- YYYYMMDD
    full_date      DATE        NOT NULL UNIQUE,
    year           INT         NOT NULL,
    quarter        INT         NOT NULL,
    month          INT         NOT NULL,
    month_name     VARCHAR(12) NOT NULL,
    year_month     CHAR(7)     NOT NULL,         -- '2024-03'
    week_of_year   INT         NOT NULL,         -- ISO week
    day_of_month   INT         NOT NULL,
    day_of_week    INT         NOT NULL,         -- 1 = Monday ... 7 = Sunday (ISO)
    day_name       VARCHAR(12) NOT NULL,
    is_weekend     BOOLEAN     NOT NULL
);

-- ---------- dim_category (SCD1: атрибути перезаписуються) ------------
-- Містить листові категорії (preferred_category). Ієрархія розгортається
-- рекурсивним CTE в etl/21_dim_category.sql.
CREATE TABLE IF NOT EXISTS dwh.dim_category (
    category_sk         SERIAL PRIMARY KEY,
    category_id         INT          NOT NULL UNIQUE,   -- natural key з OLTP
    category_name       VARCHAR(100) NOT NULL,
    parent_category_id  INT,
    top_category_name   VARCHAR(100) NOT NULL,          -- корінь ієрархії
    category_level      INT          NOT NULL,
    category_path       TEXT         NOT NULL,          -- 'Tech & Office > Electronics'
    inserted_run_id     BIGINT,
    updated_run_id      BIGINT,
    inserted_at         TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- ---------- dim_customer (SCD Type 2) --------------------------------
-- SCD2-атрибути (зміна => нова версія): country, membership_tier,
--                                        newsletter_subscribed, churned
-- SCD1-атрибути (перезапис у всіх версіях): age, gender,
--                                        acquisition_channel, registration_date
CREATE TABLE IF NOT EXISTS dwh.dim_customer (
    customer_sk            BIGSERIAL PRIMARY KEY,         -- surrogate key (на нього посилається факт)
    customer_id            VARCHAR(20)  NOT NULL,         -- natural/business key
    -- SCD2
    country                VARCHAR(100),
    membership_tier        VARCHAR(30),
    newsletter_subscribed  BOOLEAN,
    churned                BOOLEAN,
    -- SCD1
    age                    INT,
    age_group              VARCHAR(10) GENERATED ALWAYS AS (
                               CASE
                                   WHEN age IS NULL THEN 'Unknown'
                                   WHEN age < 25 THEN '<25'
                                   WHEN age < 35 THEN '25-34'
                                   WHEN age < 45 THEN '35-44'
                                   WHEN age < 55 THEN '45-54'
                                   ELSE '55+'
                               END) STORED,
    gender                 VARCHAR(20),
    acquisition_channel    VARCHAR(50),
    registration_date      DATE,
    -- службові SCD2-поля
    scd2_hash              CHAR(32)     NOT NULL,         -- md5 від SCD2-атрибутів
    valid_from             DATE         NOT NULL,
    valid_to               DATE         NOT NULL DEFAULT DATE '9999-12-31',
    is_current             BOOLEAN      NOT NULL DEFAULT TRUE,
    inserted_run_id        BIGINT,
    updated_run_id         BIGINT,
    inserted_at            TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at             TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT ck_dim_customer_range CHECK (valid_from <= valid_to)
);
-- рівно одна актуальна версія на клієнта
CREATE UNIQUE INDEX IF NOT EXISTS ux_dim_customer_current
    ON dwh.dim_customer(customer_id) WHERE is_current;
-- не може бути двох версій з однаковою датою початку
CREATE UNIQUE INDEX IF NOT EXISTS ux_dim_customer_version
    ON dwh.dim_customer(customer_id, valid_from);
CREATE INDEX IF NOT EXISTS idx_dim_customer_lookup
    ON dwh.dim_customer(customer_id, valid_from, valid_to);

-- ---------- customer_activity_fact -----------------------------------
CREATE TABLE IF NOT EXISTS dwh.customer_activity_fact (
    activity_sk                BIGSERIAL PRIMARY KEY,
    customer_id                VARCHAR(20) NOT NULL,        -- degenerate dimension
    snapshot_date_key          INT     NOT NULL REFERENCES dwh.dim_date(date_key),
    last_purchase_date_key     INT              REFERENCES dwh.dim_date(date_key),
    customer_sk                BIGINT  NOT NULL REFERENCES dwh.dim_customer(customer_sk),
    category_sk                INT     NOT NULL REFERENCES dwh.dim_category(category_sk),
    -- degenerate атрибути
    preferred_device           VARCHAR(30),
    preferred_payment_method   VARCHAR(50),
    -- міри
    total_orders               INT            NOT NULL,
    total_spend_usd            NUMERIC(12, 2) NOT NULL,
    avg_order_value_usd        NUMERIC(10, 2),
    days_since_last_purchase   INT,
    reviews_given              INT,
    avg_review_score           NUMERIC(3, 1),
    returns_made               INT,
    wishlist_items             INT,
    -- службові
    inserted_run_id            BIGINT,
    updated_run_id             BIGINT,
    inserted_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at                 TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT ux_activity_customer_snapshot UNIQUE (customer_id, snapshot_date_key)  -- ключ ідемпотентності
);
CREATE INDEX IF NOT EXISTS idx_activity_snapshot ON dwh.customer_activity_fact(snapshot_date_key);
CREATE INDEX IF NOT EXISTS idx_activity_customer ON dwh.customer_activity_fact(customer_sk);
CREATE INDEX IF NOT EXISTS idx_activity_category ON dwh.customer_activity_fact(category_sk);

COMMENT ON TABLE dwh.dim_customer           IS 'Клієнти, SCD Type 2 (valid_from/valid_to/is_current)';
COMMENT ON TABLE dwh.customer_activity_fact IS 'Періодичний знімок активності клієнтів, зерно = клієнт x дата знімка';
