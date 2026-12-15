
-- 05_dwh / checks / demo_scd2_change.sql


-- Три клієнти змінюють атрибути, за якими ведеться історія:
UPDATE customers SET membership_tier = 'Platinum'                 WHERE customer_id = (SELECT MIN(customer_id) FROM customers);
UPDATE customers SET country = 'Poland', newsletter_subscribed = TRUE
                                                                  WHERE customer_id = (SELECT MIN(customer_id) FROM customers WHERE country <> 'Poland');
UPDATE customers SET churned = NOT churned                        WHERE customer_id = (SELECT MAX(customer_id) FROM customers);
-- SCD1-атрибут: перезапишеться без нової версії
UPDATE customers SET age = age + 1                                WHERE customer_id = (SELECT MAX(customer_id) FROM customers);

