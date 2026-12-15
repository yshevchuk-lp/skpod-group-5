-- =====================================================================
-- 05_dwh / 02_staging.sql
-- Staging-таблиці повторюють структуру OLTP (01_oltp_postgres/schema.sql)
-- без PK/FK: сюди потрапляє все "як є", а перевірки робить крок data_quality.
-- Колонки dq_errors / dq_warnings заповнює etl/10_data_quality.sql.
-- =====================================================================

CREATE TABLE IF NOT EXISTS staging.stg_categories (
    category_id         INT,
    category_name       VARCHAR(100),
    parent_category_id  INT,
    dq_errors           TEXT,
    dq_warnings         TEXT
);

CREATE TABLE IF NOT EXISTS staging.stg_customers (
    customer_id               VARCHAR(20),
    country                   VARCHAR(100),
    age                       INT,
    gender                    VARCHAR(20),
    membership_tier           VARCHAR(30),
    registration_date         DATE,
    total_orders              INT,
    total_spend_usd           NUMERIC(12, 2),
    avg_order_value_usd       NUMERIC(10, 2),
    days_since_last_purchase  INT,
    preferred_category_id     INT,
    preferred_device          VARCHAR(30),
    preferred_payment_method  VARCHAR(50),
    acquisition_channel       VARCHAR(50),
    reviews_given             INT,
    avg_review_score          NUMERIC(3, 1),
    returns_made              INT,
    wishlist_items            INT,
    newsletter_subscribed     BOOLEAN,
    churned                   BOOLEAN,
    dq_errors                 TEXT,
    dq_warnings               TEXT
);

CREATE INDEX IF NOT EXISTS idx_stg_customers_id  ON staging.stg_customers(customer_id);
CREATE INDEX IF NOT EXISTS idx_stg_categories_id ON staging.stg_categories(category_id);
