-- =====================================================================
-- 05_dwh / 02_staging.sql
-- Staging-таблиці повторюють структуру OLTP (01_oltp_postgres/schema.sql)
-- без PK/FK: сюди потрапляє все "як є", а перевірки робить крок data_quality.
-- Колонки dq_errors / dq_warnings заповнює 10_data_quality.sql.
-- =====================================================================

CREATE TABLE IF NOT EXISTS staging.stg_categories (
    category_id         INT,
    category_name       VARCHAR(100),
    parent_category_id  INT,
    dq_errors           TEXT,
    dq_warnings         TEXT
);

CREATE TABLE IF NOT EXISTS staging.stg_products (
    product_id      INT,
    product_name    VARCHAR(150),
    category_id     INT,
    base_price_usd  NUMERIC(10, 2),
    dq_errors       TEXT,
    dq_warnings     TEXT
);

CREATE TABLE IF NOT EXISTS staging.stg_customers (
    customer_id            VARCHAR(20),
    country                VARCHAR(100),
    age                    INT,
    gender                 VARCHAR(20),
    membership_tier        VARCHAR(30),
    registration_date      DATE,
    acquisition_channel    VARCHAR(50),
    newsletter_subscribed  BOOLEAN,
    churned                BOOLEAN,
    dq_errors              TEXT,
    dq_warnings            TEXT
);

CREATE TABLE IF NOT EXISTS staging.stg_orders (
    order_id                      VARCHAR(20),
    customer_id                   VARCHAR(20),
    product_id                    INT,
    order_date                    DATE,
    unit_price_usd                NUMERIC(10, 2),
    quantity                      INT,
    subtotal_usd                  NUMERIC(12, 2),
    discount_pct                  NUMERIC(5, 2),
    discount_amount_usd           NUMERIC(10, 2),
    shipping_fee_usd              NUMERIC(10, 2),
    tax_pct                       NUMERIC(5, 2),
    tax_amount_usd                NUMERIC(10, 2),
    total_amount_usd              NUMERIC(12, 2),
    payment_method                VARCHAR(50),
    device_used                   VARCHAR(30),
    delivery_days                 INT,
    delivery_date                 DATE,
    order_status                  VARCHAR(30),
    returned                      BOOLEAN,
    customer_rating               NUMERIC(3, 1),
    session_duration_minutes      NUMERIC(6, 2),
    pages_viewed_before_purchase  INT,
    is_repeat_customer            BOOLEAN,
    dq_errors                     TEXT,
    dq_warnings                   TEXT
);

CREATE INDEX IF NOT EXISTS idx_stg_orders_order_id    ON staging.stg_orders(order_id);
CREATE INDEX IF NOT EXISTS idx_stg_orders_customer_id ON staging.stg_orders(customer_id);
CREATE INDEX IF NOT EXISTS idx_stg_customers_id       ON staging.stg_customers(customer_id);
CREATE INDEX IF NOT EXISTS idx_stg_products_id        ON staging.stg_products(product_id);
