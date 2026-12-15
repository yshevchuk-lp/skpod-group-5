-- =====================================================================
-- 05_dwh / checks / demo_scd2_change.sql
-- ДЕМО для захисту: імітуємо зміни в ДЖЕРЕЛІ (база customers_oltp),
-- щоб показати, як dim_customer зберігає історію (SCD2), а факт - новий знімок.
--
-- 1) Виконати цей скрипт в базі customers_oltp (pgAdmin або psql).
-- 2) Запустити конвеєр з НОВОЮ датою:
--      python 07_orchestration/run_pipeline.py run --as-of 2026-12-16
-- 3) Подивитись історію (запит внизу, в базі customers_dwh).
-- =====================================================================

-- Клієнти змінюють атрибути, за якими ведеться історія (SCD2):
UPDATE customers SET membership_tier = 'Platinum'
 WHERE customer_id = (SELECT MIN(customer_id) FROM customers WHERE membership_tier <> 'Platinum');
UPDATE customers SET country = 'Poland', newsletter_subscribed = TRUE
 WHERE customer_id = (SELECT customer_id FROM customers WHERE country <> 'Poland'
                      ORDER BY customer_id OFFSET 1 LIMIT 1);   -- інший клієнт, не перший
UPDATE customers SET churned = NOT churned
 WHERE customer_id = (SELECT MAX(customer_id) FROM customers);
-- SCD1-атрибут: перезапишеться без нової версії
UPDATE customers SET age = age + 1
 WHERE customer_id = (SELECT MAX(customer_id) FROM customers);
-- Зміна мір (потрапить у новий знімок факту)
UPDATE customers SET total_orders = total_orders + 1, total_spend_usd = total_spend_usd + 99.90,
                     days_since_last_purchase = 0
 WHERE customer_id = (SELECT MIN(customer_id) FROM customers);

-- ---------------------------------------------------------------------
-- Після запуску конвеєра - в базі customers_dwh:
--
-- SELECT customer_id, customer_sk, country, membership_tier, newsletter_subscribed, churned, age,
--        valid_from, valid_to, is_current, inserted_run_id, updated_run_id
-- FROM dwh.dim_customer
-- WHERE customer_id IN (SELECT customer_id FROM dwh.dim_customer GROUP BY customer_id HAVING COUNT(*) > 1)
-- ORDER BY customer_id, valid_from;
--
-- -- знімки того самого клієнта прив'язані до різних версій:
-- SELECT f.customer_id, d.full_date AS snapshot, c.membership_tier, c.valid_from, c.valid_to, f.total_spend_usd
-- FROM dwh.customer_activity_fact f
-- JOIN dwh.dim_date d ON d.date_key = f.snapshot_date_key
-- JOIN dwh.dim_customer c ON c.customer_sk = f.customer_sk
-- WHERE f.customer_id IN (SELECT customer_id FROM dwh.dim_customer GROUP BY customer_id HAVING COUNT(*) > 1)
-- ORDER BY f.customer_id, d.full_date;
-- ---------------------------------------------------------------------
