-- =====================================================================
-- 06_roles_access / test_roles.sql   (база customers_dwh, запускати як postgres/admin)
-- Автоматична перевірка прав: для кожної ролі пробуємо дію і порівнюємо з очікуванням.
-- Кожна дія виконується у вкладеній транзакції й одразу відкочується - дані не змінюються.
-- Запуск: python 07_orchestration/run_pipeline.py check   (або в pgAdmin / psql)
-- =====================================================================

CREATE OR REPLACE FUNCTION pg_temp.try_as(p_role TEXT, p_sql TEXT, p_expect_allowed BOOLEAN)
RETURNS TEXT
LANGUAGE plpgsql
AS $$
DECLARE
    v_allowed BOOLEAN;
    v_msg     TEXT := '';
BEGIN
    EXECUTE format('SET ROLE %I', p_role);
    BEGIN
        EXECUTE p_sql;
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = '__rollback_ok__';
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_allowed := FALSE; v_msg := SQLERRM;
        WHEN raise_exception THEN
            IF SQLERRM = '__rollback_ok__' THEN v_allowed := TRUE; ELSE v_allowed := NULL; v_msg := SQLERRM; END IF;
        WHEN OTHERS THEN
            v_allowed := NULL; v_msg := SQLERRM;
    END;
    RESET ROLE;
    RETURN CASE
        WHEN v_allowed IS NULL THEN 'ERROR: ' || v_msg
        WHEN v_allowed = p_expect_allowed THEN 'PASS'
        ELSE 'FAIL' || CASE WHEN v_msg <> '' THEN ' (' || v_msg || ')' ELSE '' END
    END;
END;
$$;

SELECT t.role_name, t.action,
       CASE WHEN t.expect_allowed THEN 'allowed' ELSE 'denied' END AS expected,
       pg_temp.try_as(t.role_name, t.sql_text, t.expect_allowed)   AS result
FROM (VALUES
    -- analyst: лише читання dwh / mart
    ('analyst',  'SELECT dwh.customer_activity_fact',            'SELECT 1 FROM dwh.customer_activity_fact LIMIT 1',                         TRUE),
    ('analyst',  'SELECT mart.mv_cohort_monthly',   'SELECT 1 FROM mart.mv_cohort_monthly LIMIT 1',                TRUE),
    ('analyst',  'SELECT staging.stg_customers',        'SELECT 1 FROM staging.stg_customers LIMIT 1',                     FALSE),
    ('analyst',  'SELECT etl.rejected_rows',         'SELECT 1 FROM etl.rejected_rows LIMIT 1',                      FALSE),
    ('analyst',  'UPDATE dwh.dim_customer',          'UPDATE dwh.dim_customer SET churned = churned',                FALSE),
    ('analyst',  'DELETE dwh.customer_activity_fact',            'DELETE FROM dwh.customer_activity_fact',                                   FALSE),
    ('analyst',  'CREATE TABLE in dwh',              'CREATE TABLE dwh.tmp_hack(id int)',                            FALSE),
    ('analyst',  'refresh marts',                    'SELECT mart.refresh_all()',                                    FALSE),
    -- etl_user: upsert у dwh, повний контроль над staging, без DELETE/TRUNCATE у dwh
    ('etl_user', 'TRUNCATE staging.stg_customers',      'TRUNCATE staging.stg_customers',                                  TRUE),
    ('etl_user', 'INSERT etl.etl_run',               'INSERT INTO etl.etl_run(as_of_date) VALUES (current_date)',    TRUE),
    ('etl_user', 'UPDATE dwh.dim_customer',          'UPDATE dwh.dim_customer SET churned = churned',                TRUE),
    ('etl_user', 'refresh marts',                    'SELECT mart.refresh_all()',                                    TRUE),
    ('etl_user', 'DELETE dwh.dim_customer (history)','DELETE FROM dwh.dim_customer',                                 FALSE),
    ('etl_user', 'TRUNCATE dwh.customer_activity_fact',          'TRUNCATE dwh.customer_activity_fact',                                      FALSE),
    ('etl_user', 'DROP TABLE dwh.customer_activity_fact',        'DROP TABLE dwh.customer_activity_fact',                                    FALSE),
    ('etl_user', 'CREATE ROLE',                      'CREATE ROLE hacker',                                           FALSE),
    -- admin: усе
    ('admin',    'DELETE dwh.customer_activity_fact',            'DELETE FROM dwh.customer_activity_fact',                                   TRUE),
    ('admin',    'SELECT etl.rejected_rows',         'SELECT 1 FROM etl.rejected_rows LIMIT 1',                      TRUE),
    ('admin',    'CREATE ROLE',                      'CREATE ROLE tmp_role_check',                                   TRUE)
) AS t(role_name, action, sql_text, expect_allowed);
