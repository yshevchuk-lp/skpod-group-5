-- =====================================================================
-- 06_roles_access / roles.sql      (виконується в базі customers_dwh)
-- Групові ролі (NOLOGIN). Реальні користувачі логіняться під своїми
-- login-ролями, які є членами груп (див. README, розділ "Ролі").
--
--   admin    - повний доступ до всіх шарів сховища, керує ролями
--   etl_user - технічна роль конвеєра: читає staging, пише dwh/etl,
--              НЕ може DELETE/TRUNCATE у dwh (історія SCD2 захищена),
--              оновлює вітрини лише через mart.refresh_all()
--   analyst  - тільки читання dwh + mart, без доступу до staging/etl
-- Скрипт ідемпотентний.
-- =====================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'admin')    THEN CREATE ROLE admin    NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'etl_user') THEN CREATE ROLE etl_user NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'analyst')  THEN CREATE ROLE analyst  NOLOGIN; END IF;
END $$;

ALTER ROLE admin CREATEROLE;

-- ---------- База даних ------------------------------------------------
DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO admin, etl_user', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO analyst', current_database());
    EXECUTE format('GRANT ALL ON DATABASE %I TO admin', current_database());
END $$;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- ---------- admin -----------------------------------------------------
GRANT ALL ON SCHEMA staging, dwh, mart, etl, security TO admin;
GRANT ALL ON ALL TABLES    IN SCHEMA staging, dwh, mart, etl, security TO admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA staging, dwh, mart, etl, security TO admin;
GRANT EXECUTE ON FUNCTION mart.refresh_all() TO admin;

-- ---------- etl_user --------------------------------------------------
GRANT USAGE ON SCHEMA staging, dwh, mart, etl TO etl_user;
-- staging: повністю перезаписується на кожному запуску
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA staging TO etl_user;
-- dwh: тільки upsert, без DELETE/TRUNCATE
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA dwh TO etl_user;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA dwh TO etl_user;
-- etl: журнал запусків і карантин
GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA etl TO etl_user;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA etl TO etl_user;
-- mart: читання + оновлення вітрин через SECURITY DEFINER функцію
GRANT SELECT ON ALL TABLES IN SCHEMA mart TO etl_user;
GRANT EXECUTE ON FUNCTION mart.refresh_all() TO etl_user;

-- ---------- analyst ---------------------------------------------------
GRANT USAGE ON SCHEMA dwh, mart TO analyst;
GRANT SELECT ON ALL TABLES IN SCHEMA dwh, mart TO analyst;   -- включно з views/matviews
REVOKE ALL ON SCHEMA staging, etl FROM analyst;               -- явно: немає доступу до сирих даних і карантину

-- ---------- Права за замовчуванням для нових об'єктів ----------------
-- (діє для об'єктів, які створюватиме роль, що виконує цей скрипт)
ALTER DEFAULT PRIVILEGES IN SCHEMA staging GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON TABLES TO etl_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA dwh     GRANT SELECT, INSERT, UPDATE ON TABLES TO etl_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA dwh     GRANT SELECT ON TABLES TO analyst;
ALTER DEFAULT PRIVILEGES IN SCHEMA dwh     GRANT USAGE, SELECT ON SEQUENCES TO etl_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA etl     GRANT SELECT, INSERT, UPDATE ON TABLES TO etl_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA etl     GRANT USAGE, SELECT ON SEQUENCES TO etl_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA mart    GRANT SELECT ON TABLES TO analyst, etl_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA staging, dwh, mart, etl, security GRANT ALL ON TABLES TO admin;
