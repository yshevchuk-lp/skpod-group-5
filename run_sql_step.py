import os
import sys
from pathlib import Path
import psycopg2
from dotenv import load_dotenv

load_dotenv(".env")


def get_connection():
    return psycopg2.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "ecommerce_oltp"),
        user=os.getenv("DB_USER", "postgres"),
        password=os.getenv("DB_PASSWORD", "23072005p"),
    )


def ensure_etl_run_id(cur) -> str:
    run_id = "1"
    as_of_date = os.getenv("ETL_AS_OF_DATE", "2026-12-15")

    cur.execute("SELECT set_config('etl.run_id', %s, true);", (run_id,))
    cur.execute("SELECT set_config('etl.as_of_date', %s, true);", (as_of_date,))

    cur.execute("""
        SELECT table_schema, table_name
        FROM information_schema.tables
        WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
          AND (table_name ILIKE '%etl%run%' OR table_name ILIKE '%pipeline%run%' OR table_name = 'etl_runs')
        ORDER BY table_schema, table_name
        LIMIT 1;
    """)
    tbl = cur.fetchone()
    if tbl:
        schema_name, table_name = tbl
        cur.execute("""
            SELECT column_name, data_type
            FROM information_schema.columns
            WHERE table_schema = %s AND table_name = %s
            ORDER BY ordinal_position;
        """, (schema_name, table_name))
        for col_name, data_type in cur.fetchall():
            if col_name in ("run_id", "etl_run_id", "id"):
                cur.execute("SAVEPOINT sp_etl_run;")
                try:
                    if data_type in ("integer", "bigint", "smallint"):
                        cur.execute(
                            f'SELECT COALESCE(MAX("{col_name}"), 0) + 1 FROM "{schema_name}"."{table_name}";'
                        )
                        nxt = cur.fetchone()
                        if nxt and nxt[0] is not None:
                            run_id = str(nxt[0])
                        cur.execute(
                            f'INSERT INTO "{schema_name}"."{table_name}" ("{col_name}") VALUES (%s) ON CONFLICT DO NOTHING;',
                            (int(run_id),),
                        )
                    else:
                        cur.execute(
                            f'INSERT INTO "{schema_name}"."{table_name}" ("{col_name}") VALUES (%s) ON CONFLICT DO NOTHING;',
                            (run_id,),
                        )
                    cur.execute("SELECT set_config('etl.run_id', %s, true);", (run_id,))
                    cur.execute("RELEASE SAVEPOINT sp_etl_run;")
                except Exception:
                    cur.execute("ROLLBACK TO SAVEPOINT sp_etl_run;")
                break

    return run_id


def run_sql_file(sql_path: str):
    path = Path(sql_path)
    if not path.exists():
        print(f"ERROR: файл не знайдено -> {path}")
        sys.exit(1)

    sql_text = path.read_text(encoding="utf-8")
    conn = get_connection()
    cur = conn.cursor()

    try:
        run_id = ensure_etl_run_id(cur)
        cur.execute(sql_text)
        if cur.description:
            cols = [desc[0] for desc in cur.description]
            rows = cur.fetchall()
            print(f"OK ({path}) [run_id={run_id}]: повернуто {len(rows)} рядків | колонки: {cols}")
            for r in rows[:15]:
                print("  ", r)
        else:
            print(f"OK ({path}) [run_id={run_id}]: виконано успішно (rowcount={cur.rowcount})")
        conn.commit()
    except Exception as exc:
        conn.rollback()
        print(f"FAIL ({path}): {exc}")
        sys.exit(1)
    finally:
        cur.close()
        conn.close()


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Використання: python run_sql_step.py <шлях_до_файлу.sql>")
        sys.exit(1)
    run_sql_file(sys.argv[1])
