#!/usr/bin/env python3
"""
Оркестратор конвеєра  OLTP (PostgreSQL) -> Data Lake (CSV/Parquet) -> DWH (Star Schema) -> вітрини BI.

Команди (запускати з КОРЕНЯ репозиторію):
    python 07_orchestration/run_pipeline.py setup [--with-rls]     # один раз: БД customers_dwh, таблиці, ролі
    python 07_orchestration/run_pipeline.py run [--as-of YYYY-MM-DD] [--with-oltp-load] [--only step1,step2]
    python 07_orchestration/run_pipeline.py status                 # останні запуски з etl_log
    python 07_orchestration/run_pipeline.py check                  # перевірки сховища + тест ролей

Кроки `run` (виконуються послідовно; кожен пишеться в etl.etl_log):
    0  oltp_load           (опційно, --with-oltp-load) скрипт Data Engineer 01_oltp_postgres/load_oltp.py
    1  extract_oltp        OLTP -> data/lake/raw/<table>/load_date=<as_of>/<table>.csv  (один знімок, REPEATABLE READ)
    2  lake_to_parquet     CSV -> Parquet: скрипт Data Engineer (PARQUET_SCRIPT=03_data_lake/export_to_datalake.py) або вбудована конвертація
    3  load_staging        raw CSV -> staging.* (TRUNCATE + COPY в одній транзакції)
    4  data_quality        перевірки -> etl.rejected_rows
    5  dim_date            календар
    6  dim_product         SCD1 + рекурсивний CTE для ієрархії категорій
    7  dim_customer_scd2   SCD Type 2
    8  sales_fact          upsert факту з point-in-time lookup клієнта
    9  refresh_marts       оновлення materialized views для Power BI

Якщо крок падає: його транзакція відкочується, крок = FAILED, наступні = SKIPPED, запуск = FAILED.
Повторний запуск безпечний (ідемпотентний): дані в DWH не дублюються.
"""
from __future__ import annotations

import argparse
import datetime as dt
import getpass
import json
import os
import socket
import subprocess
import sys
import time
import traceback
from pathlib import Path

import psycopg2
from psycopg2.extras import Json
from dotenv import load_dotenv

# ----------------------------------------------------------------------------
# Конфігурація
# ----------------------------------------------------------------------------
ROOT = Path(__file__).resolve().parents[1]
load_dotenv(ROOT / ".env")


def _env(name: str, fallback: str | None = None, default: str | None = None) -> str | None:
    """Беремо OLTP_*/DWH_*; якщо не задано - спільні DB_* (як у load_oltp.py); інакше default."""
    value = os.getenv(name)
    if value is None and fallback:
        value = os.getenv(fallback)
    return value if value is not None else default


OLTP_CONFIG = {
    "host": _env("OLTP_HOST", "DB_HOST", "localhost"),
    "port": _env("OLTP_PORT", "DB_PORT", "5432"),
    "dbname": _env("OLTP_NAME", "DB_NAME", "customers_oltp"),
    "user": _env("OLTP_USER", "DB_USER", "postgres"),
    "password": _env("OLTP_PASSWORD", "DB_PASSWORD", "postgres"),
}
DWH_CONFIG = {
    "host": _env("DWH_HOST", "DB_HOST", "localhost"),
    "port": _env("DWH_PORT", "DB_PORT", "5432"),
    "dbname": _env("DWH_NAME", None, "customers_dwh"),
    "user": _env("DWH_USER", "DB_USER", "postgres"),
    "password": _env("DWH_PASSWORD", "DB_PASSWORD", "postgres"),
}
LAKE_DIR = ROOT / _env("LAKE_DIR", None, "data/lake")
PARQUET_CODEC = _env("PARQUET_CODEC", None, "zstd")
# Власний скрипт Data Engineer для конвертації CSV -> Parquet (шлях відносно кореня репозиторію).
# Якщо не задано - використовується вбудована конвертація нижче.
PARQUET_SCRIPT = _env("PARQUET_SCRIPT", None, "")

SQL_DIR = ROOT / "05_dwh" / "sql"
ROLES_DIR = ROOT / "06_roles_access"
PIPELINE_LOCK_KEY = 2026_12_05  # ключ advisory lock: два запуски одночасно не стартують

# Колонки, які витягуємо з OLTP (= колонки staging-таблиць, без dq_*)
SOURCE_TABLES: dict[str, list[str]] = {
    "categories": ["category_id", "category_name", "parent_category_id"],
    "products": ["product_id", "product_name", "category_id", "base_price_usd"],
    "customers": ["customer_id", "country", "age", "gender", "membership_tier", "registration_date",
                  "acquisition_channel", "newsletter_subscribed", "churned"],
    "orders": ["order_id", "customer_id", "product_id", "order_date", "unit_price_usd", "quantity",
               "subtotal_usd", "discount_pct", "discount_amount_usd", "shipping_fee_usd", "tax_pct",
               "tax_amount_usd", "total_amount_usd", "payment_method", "device_used", "delivery_days",
               "delivery_date", "order_status", "returned", "customer_rating", "session_duration_minutes",
               "pages_viewed_before_purchase", "is_repeat_customer"],
}
SOURCE_ORDER_BY = {"categories": "category_id", "products": "product_id",
                   "customers": "customer_id", "orders": "order_id"}


# ----------------------------------------------------------------------------
# Допоміжне
# ----------------------------------------------------------------------------
def connect(cfg: dict, dbname: str | None = None):
    params = dict(cfg)
    if dbname:
        params["dbname"] = dbname
    return psycopg2.connect(**params, application_name="dwh_pipeline")


def read_sql(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def print_table(rows: list[tuple], headers: list[str]) -> None:
    rows = [["" if v is None else str(v) for v in r] for r in rows]
    widths = [max([len(h)] + [len(r[i]) for r in rows]) for i, h in enumerate(headers)]
    line = "-+-".join("-" * w for w in widths)
    print(" | ".join(h.ljust(w) for h, w in zip(headers, widths)))
    print(line)
    for r in rows:
        print(" | ".join(v.ljust(w) for v, w in zip(r, widths)))


class RunContext:
    def __init__(self, run_id: int, as_of: dt.date, log_conn):
        self.run_id = run_id
        self.as_of = as_of
        self.log_conn = log_conn  # окреме autocommit-з'єднання тільки для журналу

    def raw_csv(self, table: str) -> Path:
        return LAKE_DIR / "raw" / table / f"load_date={self.as_of.isoformat()}" / f"{table}.csv"


def run_sql_step(ctx: RunContext, sql_file: Path) -> dict:
    """Виконує SQL-файл ETL в ОДНІЙ транзакції. Останній SELECT файлу повертає лічильники."""
    conn = connect(DWH_CONFIG)
    try:
        with conn:  # commit при успіху, rollback при помилці
            with conn.cursor() as cur:
                cur.execute("SELECT set_config('etl.run_id', %s, true), set_config('etl.as_of_date', %s, true)",
                            (str(ctx.run_id), ctx.as_of.isoformat()))
                cur.execute(read_sql(sql_file))
                if cur.description is None:
                    return {}
                row = cur.fetchone()
                cols = [d[0] for d in cur.description]
                return dict(zip(cols, row))
    finally:
        conn.close()


# ----------------------------------------------------------------------------
# Кроки
# ----------------------------------------------------------------------------
def step_oltp_load(ctx: RunContext) -> dict:
    """Крок Data Engineer: завантаження CSV у OLTP (його скрипт ідемпотентний: ON CONFLICT DO NOTHING)."""
    script = ROOT / "01_oltp_postgres" / "load_oltp.py"
    res = subprocess.run([sys.executable, str(script)], cwd=ROOT, capture_output=True, text=True,
                         encoding="utf-8", errors="replace", env={**os.environ, "PYTHONIOENCODING": "utf-8"})
    if res.returncode != 0:
        raise RuntimeError(f"load_oltp.py failed:\n{res.stderr[-2000:]}")
    return {"details": {"stdout": res.stdout.strip()[-500:]}}


def step_extract_oltp(ctx: RunContext) -> dict:
    """OLTP -> CSV у Data Lake. Усі таблиці з одного знімка (REPEATABLE READ), запис атомарний."""
    conn = connect(OLTP_CONFIG)
    conn.set_session(isolation_level="REPEATABLE READ", readonly=True)
    counts = {}
    try:
        with conn.cursor() as cur:
            for table, cols in SOURCE_TABLES.items():
                target = ctx.raw_csv(table)
                target.parent.mkdir(parents=True, exist_ok=True)
                tmp = target.with_suffix(".csv.tmp")
                query = f"SELECT {', '.join(cols)} FROM {table} ORDER BY {SOURCE_ORDER_BY[table]}"
                with open(tmp, "w", encoding="utf-8", newline="") as f:
                    cur.copy_expert(f"COPY ({query}) TO STDOUT WITH (FORMAT csv, HEADER true)", f)
                counts[table] = cur.rowcount
                os.replace(tmp, target)  # перезапис того ж load_date => ідемпотентно
        conn.commit()
    finally:
        conn.close()
    return {"rows_read": sum(counts.values()),
            "details": {"rows": counts, "lake_dir": str(LAKE_DIR.relative_to(ROOT))}}


def run_parquet_script(ctx: RunContext) -> dict:
    """Запускає скрипт Data Engineer (PARQUET_SCRIPT). Він отримує параметри через змінні середовища:
    RAW_DIR (папка raw CSV цього запуску), LAKE_DIR, LOAD_DATE, PARQUET_CODEC, RUN_ID."""
    script = ROOT / PARQUET_SCRIPT
    if not script.exists():
        raise FileNotFoundError(f"PARQUET_SCRIPT не знайдено: {script}")
    env = {**os.environ, "PYTHONIOENCODING": "utf-8",
           "LAKE_DIR": str(LAKE_DIR), "RAW_DIR": str(LAKE_DIR / "raw"),
           "LOAD_DATE": ctx.as_of.isoformat(), "PARQUET_CODEC": PARQUET_CODEC, "RUN_ID": str(ctx.run_id)}
    res = subprocess.run([sys.executable, str(script)], cwd=ROOT, capture_output=True, text=True,
                         encoding="utf-8", errors="replace", env=env)
    if res.returncode != 0:
        raise RuntimeError(f"{PARQUET_SCRIPT} failed:\n{(res.stderr or res.stdout)[-2000:]}")
    rows = 0
    for t in SOURCE_TABLES:
        with open(ctx.raw_csv(t), "r", encoding="utf-8") as f:
            rows += max(sum(1 for _ in f) - 1, 0)
    pq_files = list(LAKE_DIR.rglob("*.parquet"))
    return {"rows_read": rows,
            "details": {"script": PARQUET_SCRIPT, "parquet_files": len(pq_files),
                        "parquet_kb": round(sum(p.stat().st_size for p in pq_files) / 1024, 1),
                        "stdout": res.stdout.strip()[-300:]}}


def step_lake_to_parquet(ctx: RunContext) -> dict:
    """raw CSV -> curated Parquet. orders партиціоновано за order_month.
    Примітка: якщо Data Engineer має власний скрипт конвертації - підставте його виклик тут."""
    if PARQUET_SCRIPT:
        return run_parquet_script(ctx)

    import pandas as pd
    import pyarrow as pa
    import pyarrow.parquet as pq

    curated = LAKE_DIR / "curated"
    details = {"codec": PARQUET_CODEC}
    total = 0
    for table in SOURCE_TABLES:
        df = pd.read_csv(ctx.raw_csv(table))
        total += len(df)
        if table == "orders":
            df["order_month"] = df["order_date"].astype(str).str[:7]
            pq.write_to_dataset(
                pa.Table.from_pandas(df, preserve_index=False),
                root_path=str(curated / "orders"),
                partition_cols=["order_month"],
                compression=PARQUET_CODEC,
                existing_data_behavior="delete_matching",  # перезапис партицій => ідемпотентно
                basename_template="part-{i}.parquet",
            )
            details["orders_partitions"] = int(df["order_month"].nunique())
        else:
            out = curated / table / f"{table}.parquet"
            out.parent.mkdir(parents=True, exist_ok=True)
            pq.write_table(pa.Table.from_pandas(df, preserve_index=False), out, compression=PARQUET_CODEC)
    csv_bytes = sum(ctx.raw_csv(t).stat().st_size for t in SOURCE_TABLES)
    pq_bytes = sum(p.stat().st_size for p in curated.rglob("*.parquet"))
    details.update({"csv_kb": round(csv_bytes / 1024, 1), "parquet_kb": round(pq_bytes / 1024, 1)})
    return {"rows_read": total, "details": details}


def step_load_staging(ctx: RunContext) -> dict:
    """Data Lake (raw CSV) -> staging.*  : TRUNCATE + COPY в одній транзакції."""
    conn = connect(DWH_CONFIG)
    counts = {}
    try:
        with conn:
            with conn.cursor() as cur:
                cur.execute("TRUNCATE staging.stg_categories, staging.stg_products, "
                            "staging.stg_customers, staging.stg_orders")
                for table, cols in SOURCE_TABLES.items():
                    with open(ctx.raw_csv(table), "r", encoding="utf-8") as f:
                        cur.copy_expert(
                            f"COPY staging.stg_{table} ({', '.join(cols)}) FROM STDIN WITH (FORMAT csv, HEADER true)", f)
                    counts[table] = cur.rowcount
                cur.execute("ANALYZE staging.stg_orders; ANALYZE staging.stg_customers;")
    finally:
        conn.close()
    return {"rows_read": sum(counts.values()), "details": {"rows": counts}}


def sql_step(filename: str):
    def _step(ctx: RunContext) -> dict:
        return run_sql_step(ctx, SQL_DIR / "etl" / filename)
    _step.__doc__ = f"SQL: 05_dwh/sql/etl/{filename}"
    return _step


def step_refresh_marts(ctx: RunContext) -> dict:
    conn = connect(DWH_CONFIG)
    try:
        with conn:
            with conn.cursor() as cur:
                cur.execute("SELECT mart.refresh_all()")
                n = cur.fetchone()[0]
                cur.execute("SELECT COUNT(*) FROM mart.mv_revenue_monthly")
                months = cur.fetchone()[0]
    finally:
        conn.close()
    return {"details": {"materialized_views_refreshed": n, "months_in_revenue_mart": months}}


STEPS = [
    ("oltp_load", step_oltp_load),
    ("extract_oltp", step_extract_oltp),
    ("lake_to_parquet", step_lake_to_parquet),
    ("load_staging", step_load_staging),
    ("data_quality", sql_step("10_data_quality.sql")),
    ("dim_date", sql_step("20_dim_date.sql")),
    ("dim_product", sql_step("21_dim_product.sql")),
    ("dim_customer_scd2", sql_step("22_dim_customer_scd2.sql")),
    ("sales_fact", sql_step("30_sales_fact.sql")),
    ("refresh_marts", step_refresh_marts),
]


# ----------------------------------------------------------------------------
# Журнал (etl_run / etl_log)
# ----------------------------------------------------------------------------
def log_step_start(ctx: RunContext, order: int, name: str) -> int:
    with ctx.log_conn.cursor() as cur:
        cur.execute(
            """INSERT INTO etl.etl_log (run_id, step_order, step_name, status)
               VALUES (%s, %s, %s, 'RUNNING') RETURNING log_id""", (ctx.run_id, order, name))
        return cur.fetchone()[0]


def log_step_end(ctx: RunContext, log_id: int, status: str, result: dict | None = None, error: str | None = None):
    result = result or {}
    with ctx.log_conn.cursor() as cur:
        cur.execute(
            """UPDATE etl.etl_log
                  SET status = %s, finished_at = clock_timestamp(),
                      rows_read = %s, rows_inserted = %s, rows_updated = %s, rows_rejected = %s,
                      details = %s, error_message = %s
                WHERE log_id = %s""",
            (status, result.get("rows_read"), result.get("rows_inserted"), result.get("rows_updated"),
             result.get("rows_rejected"), Json(result.get("details")) if result.get("details") else None,
             error, log_id))


def log_step_skipped(ctx: RunContext, order: int, name: str, reason: str):
    with ctx.log_conn.cursor() as cur:
        cur.execute(
            """INSERT INTO etl.etl_log (run_id, step_order, step_name, status, finished_at, error_message)
               VALUES (%s, %s, %s, 'SKIPPED', clock_timestamp(), %s)""", (ctx.run_id, order, name, reason))


# ----------------------------------------------------------------------------
# Команди
# ----------------------------------------------------------------------------
def cmd_run(args) -> int:
    as_of = dt.date.fromisoformat(args.as_of) if args.as_of else dt.date.today()
    only = set(s.strip() for s in args.only.split(",")) if args.only else None
    if only:
        unknown = only - {n for n, _ in STEPS}
        if unknown:
            print(f"Невідомі кроки: {', '.join(sorted(unknown))}. Доступні: {', '.join(n for n, _ in STEPS)}")
            return 2

    log_conn = connect(DWH_CONFIG)
    log_conn.autocommit = True
    with log_conn.cursor() as cur:
        cur.execute("SELECT pg_try_advisory_lock(%s)", (PIPELINE_LOCK_KEY,))
        if not cur.fetchone()[0]:
            print("Інший запуск конвеєра вже виконується - вихід.")
            return 3
        cur.execute(
            """INSERT INTO etl.etl_run (as_of_date, triggered_by, host, args)
               VALUES (%s, %s, %s, %s) RETURNING run_id""",
            (as_of, args.triggered_by or getpass.getuser(), socket.gethostname(),
             Json({k: v for k, v in vars(args).items() if k != "func"})))
        run_id = cur.fetchone()[0]

    ctx = RunContext(run_id, as_of, log_conn)
    print(f"== Запуск конвеєра run_id={run_id}, as_of={as_of} ==")
    failed_step = None
    error_text = None

    for order, (name, func) in enumerate(STEPS):
        if name == "oltp_load" and not args.with_oltp_load and not (only and name in only):
            continue
        if only and name not in only:
            continue
        if failed_step:
            log_step_skipped(ctx, order, name, f"skipped: step '{failed_step}' failed")
            print(f"  [{order}] {name:<18} SKIPPED")
            continue
        log_id = log_step_start(ctx, order, name)
        t0 = time.perf_counter()
        try:
            result = func(ctx) or {}
            log_step_end(ctx, log_id, "SUCCESS", result)
            dur = time.perf_counter() - t0
            counts = ", ".join(f"{k.replace('rows_', '')}={result[k]}" for k in
                               ("rows_read", "rows_inserted", "rows_updated", "rows_rejected")
                               if result.get(k) is not None)
            print(f"  [{order}] {name:<18} SUCCESS  {dur:6.2f}s  {counts}")
        except Exception as exc:  # noqa: BLE001 - логуємо будь-яку помилку кроку
            failed_step = name
            error_text = f"{type(exc).__name__}: {exc}".strip()
            log_step_end(ctx, log_id, "FAILED", error=error_text + "\n" + traceback.format_exc()[-3000:])
            print(f"  [{order}] {name:<18} FAILED   {error_text}")

    status = "FAILED" if failed_step else "SUCCESS"
    with log_conn.cursor() as cur:
        cur.execute("UPDATE etl.etl_run SET status=%s, finished_at=clock_timestamp(), error_message=%s WHERE run_id=%s",
                    (status, error_text, run_id))
        cur.execute("SELECT pg_advisory_unlock(%s)", (PIPELINE_LOCK_KEY,))
    log_conn.close()
    print(f"== run_id={run_id} завершено: {status} ==")
    return 0 if status == "SUCCESS" else 1


def cmd_setup(args) -> int:
    # 1. База customers_dwh (CREATE DATABASE не можна в транзакції)
    conn = connect(DWH_CONFIG, dbname="postgres")
    conn.autocommit = True
    with conn.cursor() as cur:
        cur.execute("SELECT 1 FROM pg_database WHERE datname = %s", (DWH_CONFIG["dbname"],))
        if cur.fetchone() is None:
            cur.execute(f'CREATE DATABASE "{DWH_CONFIG["dbname"]}"')
            print(f"Створено базу {DWH_CONFIG['dbname']}")
        else:
            print(f"База {DWH_CONFIG['dbname']} вже існує")
    conn.close()

    # 2. Об'єкти DWH + ролі
    files = [SQL_DIR / "00_schemas.sql", SQL_DIR / "01_etl_control.sql", SQL_DIR / "02_staging.sql",
             SQL_DIR / "03_star_schema.sql", SQL_DIR / "04_marts.sql", ROLES_DIR / "roles.sql"]
    if args.with_rls:
        files.append(ROLES_DIR / "rls_analyst.sql")
    conn = connect(DWH_CONFIG)
    with conn:
        with conn.cursor() as cur:
            for f in files:
                cur.execute(read_sql(f))
                print(f"  OK  {f.relative_to(ROOT)}")
    conn.close()

    # 3. Право читати джерело для etl_user
    # Чи існує база-джерело? Перевіряємо через службову базу postgres: підключення до неіснуючої бази
    # на Windows з не-UTF8 локаллю дає UnicodeDecodeError замість зрозумілої помилки.
    admin = connect(OLTP_CONFIG, dbname="postgres")
    admin.autocommit = True
    with admin.cursor() as cur:
        cur.execute("SELECT 1 FROM pg_database WHERE datname = %s", (OLTP_CONFIG["dbname"],))
        oltp_exists = cur.fetchone() is not None
    admin.close()
    if not oltp_exists:
        print(f"База {OLTP_CONFIG['dbname']} ще не існує - завантажуємо CSV у OLTP (01_oltp_postgres/load_oltp.py)")
        res = subprocess.run([sys.executable, str(ROOT / "01_oltp_postgres" / "load_oltp.py")],
                             cwd=ROOT, capture_output=True, text=True, encoding="utf-8", errors="replace",
                             env={**os.environ, "PYTHONIOENCODING": "utf-8"})
        if res.returncode != 0:
            raise RuntimeError(f"load_oltp.py failed:\n{res.stderr[-2000:]}")
        print(res.stdout.strip())
    conn = connect(OLTP_CONFIG)
    with conn:
        with conn.cursor() as cur:
            cur.execute(read_sql(ROLES_DIR / "oltp_read_grant.sql"))
            print(f"  OK  06_roles_access/oltp_read_grant.sql  (база {OLTP_CONFIG['dbname']})")
    conn.close()
    print("Setup завершено. Далі: python 07_orchestration/run_pipeline.py run")
    return 0


def cmd_status(args) -> int:
    conn = connect(DWH_CONFIG)
    with conn.cursor() as cur:
        cur.execute("""SELECT run_id, as_of_date, status, triggered_by,
                              to_char(started_at, 'YYYY-MM-DD HH24:MI:SS'), duration_sec,
                              rows_inserted, rows_updated, rows_rejected
                       FROM mart.v_etl_runs ORDER BY run_id DESC LIMIT %s""", (args.last,))
        print_table(cur.fetchall(), ["run_id", "as_of", "status", "by", "started", "sec",
                                     "inserted", "updated", "rejected"])
        cur.execute("SELECT MAX(run_id) FROM etl.etl_run")
        last = cur.fetchone()[0]
        if last:
            print(f"\nКроки run_id={last}:")
            cur.execute("""SELECT step_order, step_name, status,
                                  ROUND(EXTRACT(EPOCH FROM finished_at - started_at)::numeric, 2),
                                  rows_read, rows_inserted, rows_updated, rows_rejected,
                                  LEFT(COALESCE(error_message, details::text, ''), 70)
                           FROM etl.etl_log WHERE run_id = %s ORDER BY step_order""", (last,))
            print_table(cur.fetchall(), ["#", "step", "status", "sec", "read", "ins", "upd", "rej", "details/error"])
    conn.close()
    return 0


def cmd_check(args) -> int:
    conn = connect(DWH_CONFIG)
    conn.autocommit = True
    rc = 0
    with conn.cursor() as cur:
        print("== Перевірки сховища (05_dwh/sql/checks/verify_dwh.sql) ==")
        cur.execute(read_sql(SQL_DIR / "checks" / "verify_dwh.sql"))
        rows = cur.fetchall()
        print_table(rows, [d[0] for d in cur.description])
        rc |= any(r[-1] == "FAIL" for r in rows)
        print("\n== Тест ролей (06_roles_access/test_roles.sql) ==")
        try:
            cur.execute(read_sql(ROLES_DIR / "test_roles.sql"))
            rows = cur.fetchall()
            print_table(rows, [d[0] for d in cur.description])
            rc |= any(not r[-1].startswith("PASS") for r in rows)
        except psycopg2.Error as exc:
            print(f"Тест ролей потребує прав admin/postgres: {exc}".strip())
            rc = 1
    conn.close()
    return int(rc)


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")  # кирилиця в консолі Windows
    p = argparse.ArgumentParser(description="customers DWH pipeline orchestrator")
    sub = p.add_subparsers(dest="command", required=True)

    s = sub.add_parser("setup", help="створити customers_dwh, таблиці, вітрини, ролі")
    s.add_argument("--with-rls", action="store_true", help="застосувати Row-Level Security для analyst")
    s.set_defaults(func=cmd_setup)

    r = sub.add_parser("run", help="запустити конвеєр")
    r.add_argument("--as-of", help="бізнес-дата завантаження YYYY-MM-DD (за замовчуванням сьогодні)")
    r.add_argument("--with-oltp-load", action="store_true", help="спершу виконати 01_oltp_postgres/load_oltp.py")
    r.add_argument("--only", help="виконати лише вказані кроки (через кому), для налагодження")
    r.add_argument("--triggered-by", help="хто запустив (cron, airflow, ім'я)")
    r.set_defaults(func=cmd_run)

    st = sub.add_parser("status", help="показати останні запуски")
    st.add_argument("--last", type=int, default=5)
    st.set_defaults(func=cmd_status)

    c = sub.add_parser("check", help="перевірки цілісності DWH і тест ролей")
    c.set_defaults(func=cmd_check)

    args = p.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
