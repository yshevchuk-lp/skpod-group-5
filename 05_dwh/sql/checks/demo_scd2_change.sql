-- =====================================================================
-- 05_dwh / checks / demo_scd2_change.sql
-- ДЕМО для захисту: імітуємо зміни в ДЖЕРЕЛІ (база ecommerce_oltp),
-- щоб показати, як dim_customer зберігає історію (SCD2).
--
-- 1) Виконати цей скрипт в базі ecommerce_oltp (pgAdmin або psql).
-- 2) Запустити конвеєр:  python 07_orchestration/run_pipeline.py run
-- 3) Подивитись історію (запит внизу, в базі ecommerce_dwh).
-- =====================================================================

-- Три клієнти змінюють атрибути, за якими ведеться історія:
UPDATE customers SET membership_tier = 'Platinum'                 WHERE customer_id = (SELECT MIN(customer_id) FROM customers);
UPDATE customers SET country = 'Poland', newsletter_subscribed = TRUE
                                                                  WHERE customer_id = (SELECT MIN(customer_id) FROM customers WHERE country <> 'Poland');
UPDATE customers SET churned = NOT churned                        WHERE customer_id = (SELECT MAX(customer_id) FROM customers);
-- SCD1-атрибут: перезапишеться без нової версії
UPDATE customers SET age = age + 1                                WHERE customer_id = (SELECT MAX(customer_id) FROM customers);

-- ---------------------------------------------------------------------
-- Після запуску конвеєра - в базі ecommerce_dwh:
--
-- SELECT customer_id, customer_sk, country, membership_tier, newsletter_subscribed, churned, age,
--        valid_from, valid_to, is_current, inserted_run_id, updated_run_id
-- FROM dwh.dim_customer
-- WHERE customer_id IN (SELECT customer_id FROM dwh.dim_customer GROUP BY customer_id HAVING COUNT(*) > 1)
-- ORDER BY customer_id, valid_from;
-- ---------------------------------------------------------------------
