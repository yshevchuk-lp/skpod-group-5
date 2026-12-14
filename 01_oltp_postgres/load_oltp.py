import os
import pandas as pd
import psycopg2
from dotenv import load_dotenv
from psycopg2.extras import execute_values

load_dotenv()
DB_CONFIG = {
    "host": os.getenv("DB_HOST", "localhost"),
    "port": os.getenv("DB_PORT", "5432"),
    "dbname": os.getenv("DB_NAME", "ecommerce_oltp"),
    "user": os.getenv("DB_USER", "postgres"),
    "password": os.getenv("DB_PASSWORD", "postgres"),
}

DATA_DIR = "data"

PARENT_MAP = {
    "Electronics": "Tech & Office",
    "Office Supplies": "Tech & Office",
    "Books": "Tech & Office",
    "Home & Kitchen": "Home & Lifestyle",
    "Food & Grocery": "Home & Lifestyle",
    "Toys & Games": "Home & Lifestyle",
    "Pet Supplies": "Home & Lifestyle",
    "Clothing & Apparel": "Fashion & Beauty",
    "Jewelry & Accessories": "Fashion & Beauty",
    "Beauty & Personal Care": "Fashion & Beauty",
    "Health & Wellness": "Fashion & Beauty",
    "Automotive": "Auto & Outdoors",
    "Sports & Outdoors": "Auto & Outdoors",
    "Travel & Luggage": "Auto & Outdoors",
}


def main():
    conn = psycopg2.connect(**DB_CONFIG)
    cur = conn.cursor()

    with open("01_oltp_postgres/schema.sql", "r", encoding="utf-8") as f:
        cur.execute(f.read())

    products_df = pd.read_csv(f"{DATA_DIR}/product_summary.csv")
    orders_df = pd.read_csv(f"{DATA_DIR}/orders.csv")
    customers_df = pd.read_csv(f"{DATA_DIR}/customers.csv")

    all_categories = sorted(set(products_df["category"].unique()) | set(orders_df["category"].unique()))
    parent_names = sorted(set(PARENT_MAP.values()) | {"Other"})

    execute_values(
        cur,
        "INSERT INTO categories (category_name, parent_category_id) VALUES %s ON CONFLICT (category_name) DO NOTHING",
        [(p, None) for p in parent_names],
    )
    cur.execute("SELECT category_name, category_id FROM categories WHERE parent_category_id IS NULL")
    parent_ids = dict(cur.fetchall())

    child_rows = [(cat, parent_ids[PARENT_MAP.get(cat, "Other")]) for cat in all_categories]
    execute_values(
        cur,
        "INSERT INTO categories (category_name, parent_category_id) VALUES %s ON CONFLICT (category_name) DO NOTHING",
        child_rows,
    )
    cur.execute("SELECT category_name, category_id FROM categories WHERE parent_category_id IS NOT NULL")
    category_ids = dict(cur.fetchall())

    prod_rows = [
        (row["product_name"], category_ids[row["category"]], float(row["avg_price"]))
        for _, row in products_df.iterrows()
    ]
    execute_values(
        cur,
        """
        INSERT INTO products (product_name, category_id, base_price_usd)
        VALUES %s ON CONFLICT (product_name, category_id) DO NOTHING
        """,
        prod_rows,
    )
    cur.execute("SELECT product_name, category_id, product_id FROM products")
    product_map = {(name, cid): pid for name, cid, pid in cur.fetchall()}

    cust_rows = [
        (
            row["customer_id"],
            row["country"],
            int(row["age"]),
            row["gender"],
            row["membership_tier"],
            row["registration_date"],
            row["acquisition_channel"],
            bool(row["newsletter_subscribed"]),
            bool(row["churned"]),
        )
        for _, row in customers_df.iterrows()
    ]
    execute_values(
        cur,
        """
        INSERT INTO customers (
            customer_id, country, age, gender, membership_tier,
            registration_date, acquisition_channel, newsletter_subscribed, churned
        ) VALUES %s ON CONFLICT (customer_id) DO NOTHING
        """,
        cust_rows,
    )

    order_rows = []
    for _, row in orders_df.iterrows():
        cid = category_ids[row["category"]]
        pid = product_map[(row["product_name"], cid)]
        rating = None if pd.isna(row["customer_rating"]) else float(row["customer_rating"])
        deliv_date = None if pd.isna(row["delivery_date"]) else row["delivery_date"]
        deliv_days = None if pd.isna(row["delivery_days"]) else int(row["delivery_days"])

        order_rows.append((
            row["order_id"],
            row["customer_id"],
            pid,
            row["order_date"],
            float(row["unit_price_usd"]),
            int(row["quantity"]),
            float(row["subtotal_usd"]),
            float(row["discount_pct"]),
            float(row["discount_amount_usd"]),
            float(row["shipping_fee_usd"]),
            float(row["tax_pct"]),
            float(row["tax_amount_usd"]),
            float(row["total_amount_usd"]),
            row["payment_method"],
            row["device_used"],
            deliv_days,
            deliv_date,
            row["order_status"],
            bool(row["returned"]),
            rating,
            float(row["session_duration_minutes"]),
            int(row["pages_viewed_before_purchase"]),
            bool(row["is_repeat_customer"]),
        ))

    execute_values(
        cur,
        """
        INSERT INTO orders (
            order_id, customer_id, product_id, order_date, unit_price_usd, quantity,
            subtotal_usd, discount_pct, discount_amount_usd, shipping_fee_usd,
            tax_pct, tax_amount_usd, total_amount_usd, payment_method, device_used,
            delivery_days, delivery_date, order_status, returned, customer_rating,
            session_duration_minutes, pages_viewed_before_purchase, is_repeat_customer
        ) VALUES %s ON CONFLICT (order_id) DO NOTHING
        """,
        order_rows,
    )

    conn.commit()
    cur.close()
    conn.close()
    print(f"Завантажено: {len(cust_rows)} клієнтів, {len(prod_rows)} товарів, {len(order_rows)} замовлень")


if __name__ == "__main__":
    main()
