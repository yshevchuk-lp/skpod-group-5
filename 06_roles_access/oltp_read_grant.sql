-- =====================================================================
-- 06_roles_access / oltp_read_grant.sql   (виконується в базі customers_oltp)
-- Конвеєр (etl_user) має право лише ЧИТАТИ джерело. Admin - повний доступ.
-- Ролі admin/etl_user створюються в roles.sql (ролі в PostgreSQL спільні для всього сервера).
-- =====================================================================
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO etl_user, admin', current_database());
END $$;

GRANT USAGE  ON SCHEMA public TO etl_user, admin;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO etl_user;
GRANT ALL    ON ALL TABLES IN SCHEMA public TO admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO etl_user;
