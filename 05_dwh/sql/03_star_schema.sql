-- =====================================================================
-- 05_dwh / 03_star_schema.sql
-- Star Schema:
--                     dim_date
--                        |
--   dim_customer --- sales_fact --- dim_product
--      (SCD2)            |
--                     dim_date (delivery_date_key, role-playing)
--
-- Зерно факту: 1 рядок = 1 замовлення (order_id; в OLTP одне замовлення = один товар).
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

-- ---------- dim_product (SCD1: атрибути перезаписуються) -------------
CREATE TABLE IF NOT EXISTS dwh.dim_product (
    product_sk          SERIAL PRIMARY KEY,
    product_id          INT          NOT NULL UNIQUE,   -- natural key з OLTP
    product_name        VARCHAR(150) NOT NULL,
    category_id         INT          NOT NULL,
    category_name       VARCHAR(100) NOT NULL,
    top_category_name   VARCHAR(100) NOT NULL,          -- корінь ієрархії (рекурсивний CTE)
    category_level      INT          NOT NULL,
    category_path       TEXT         NOT NULL,          -- 'Tech & Office > Electronics'
    base_price_usd      NUMERIC(10, 2),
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

-- ---------- sales_fact -----------------------------------------------
CREATE TABLE IF NOT EXISTS dwh.sales_fact (
    sales_sk                      BIGSERIAL PRIMARY KEY,
    order_id                      VARCHAR(20) NOT NULL UNIQUE,   -- degenerate dimension; ключ ідемпотентності
    order_date_key                INT     NOT NULL REFERENCES dwh.dim_date(date_key),
    delivery_date_key             INT              REFERENCES dwh.dim_date(date_key),
    customer_sk                   BIGINT  NOT NULL REFERENCES dwh.dim_customer(customer_sk),
    product_sk                    INT     NOT NULL REFERENCES dwh.dim_product(product_sk),
    -- degenerate атрибути замовлення
    order_status                  VARCHAR(30),
    payment_method                VARCHAR(50),
    device_used                   VARCHAR(30),
    returned                      BOOLEAN,
    is_repeat_customer            BOOLEAN,
    -- міри
    quantity                      INT            NOT NULL,
    unit_price_usd                NUMERIC(10, 2) NOT NULL,
    subtotal_usd                  NUMERIC(12, 2),
    discount_pct                  NUMERIC(5, 2),
    discount_amount_usd           NUMERIC(10, 2),
    shipping_fee_usd              NUMERIC(10, 2),
    tax_amount_usd                NUMERIC(10, 2),
    total_amount_usd              NUMERIC(12, 2) NOT NULL,
    customer_rating               NUMERIC(3, 1),
    delivery_days                 INT,
    session_duration_minutes      NUMERIC(6, 2),
    pages_viewed_before_purchase  INT,
    -- службові
    inserted_run_id               BIGINT,
    updated_run_id                BIGINT,
    inserted_at                   TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at                    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sales_fact_date     ON dwh.sales_fact(order_date_key);
CREATE INDEX IF NOT EXISTS idx_sales_fact_customer ON dwh.sales_fact(customer_sk);
CREATE INDEX IF NOT EXISTS idx_sales_fact_product  ON dwh.sales_fact(product_sk);

COMMENT ON TABLE dwh.dim_customer IS 'Клієнти, SCD Type 2 (valid_from/valid_to/is_current)';
COMMENT ON TABLE dwh.sales_fact   IS 'Факт продажів, зерно = одне замовлення';
