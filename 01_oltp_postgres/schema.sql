CREATE TABLE IF NOT EXISTS categories (
    category_id SERIAL PRIMARY KEY,
    category_name VARCHAR(100) NOT NULL UNIQUE,
    parent_category_id INT REFERENCES categories(category_id)
);

CREATE TABLE IF NOT EXISTS products (
    product_id SERIAL PRIMARY KEY,
    product_name VARCHAR(150) NOT NULL,
    category_id INT NOT NULL REFERENCES categories(category_id),
    base_price_usd NUMERIC(10, 2),
    UNIQUE (product_name, category_id)
);

CREATE TABLE IF NOT EXISTS customers (
    customer_id VARCHAR(20) PRIMARY KEY,
    country VARCHAR(100),
    age INT,
    gender VARCHAR(20),
    membership_tier VARCHAR(30),
    registration_date DATE,
    acquisition_channel VARCHAR(50),
    newsletter_subscribed BOOLEAN,
    churned BOOLEAN
);

CREATE TABLE IF NOT EXISTS orders (
    order_id VARCHAR(20) PRIMARY KEY,
    customer_id VARCHAR(20) NOT NULL REFERENCES customers(customer_id),
    product_id INT NOT NULL REFERENCES products(product_id),
    order_date DATE NOT NULL,
    unit_price_usd NUMERIC(10, 2) NOT NULL,
    quantity INT NOT NULL,
    subtotal_usd NUMERIC(12, 2),
    discount_pct NUMERIC(5, 2),
    discount_amount_usd NUMERIC(10, 2),
    shipping_fee_usd NUMERIC(10, 2),
    tax_pct NUMERIC(5, 2),
    tax_amount_usd NUMERIC(10, 2),
    total_amount_usd NUMERIC(12, 2) NOT NULL,
    payment_method VARCHAR(50),
    device_used VARCHAR(30),
    delivery_days INT,
    delivery_date DATE,
    order_status VARCHAR(30),
    returned BOOLEAN,
    customer_rating NUMERIC(3, 1),
    session_duration_minutes NUMERIC(6, 2),
    pages_viewed_before_purchase INT,
    is_repeat_customer BOOLEAN
);

CREATE INDEX IF NOT EXISTS idx_orders_customer_id ON orders(customer_id);
CREATE INDEX IF NOT EXISTS idx_orders_product_id ON orders(product_id);
CREATE INDEX IF NOT EXISTS idx_orders_order_date ON orders(order_date);
CREATE INDEX IF NOT EXISTS idx_products_category_id ON products(category_id);
CREATE INDEX IF NOT EXISTS idx_customers_country ON customers(country);
