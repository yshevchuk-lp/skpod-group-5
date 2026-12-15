import os
import shutil
import time
from pathlib import Path

import pandas as pd
import psycopg2
from dotenv import load_dotenv

ROOT_DIR = Path(__file__).resolve().parent.parent
LAKE_DIR = ROOT_DIR / os.getenv("LAKE_DIR", "data/lake")
CSV_DIR = LAKE_DIR / "raw_csv"
PARQUET_DIR = LAKE_DIR / "parquet"
BENCHMARK_DIR = LAKE_DIR / "_codec_benchmark_tmp"
BENCHMARK_REPORT = Path(__file__).resolve().parent / "codec_benchmark.csv"

TABLES = ["categories", "products", "customers", "orders"]
CODECS = ["none", "snappy", "gzip", "zstd"]
CHOSEN_CODEC = "zstd"


def get_connection():
    load_dotenv(ROOT_DIR / ".env")
    return psycopg2.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=os.getenv("DB_PORT", "5432"),
        dbname=os.getenv("DB_NAME", "ecommerce_oltp"),
        user=os.getenv("DB_USER", "postgres"),
        password=os.getenv("DB_PASSWORD", "postgres"),
    )


def fetch_table(conn, table_name: str) -> pd.DataFrame:
    with conn.cursor() as cur:
        cur.execute(f"SELECT * FROM {table_name};")
        columns = [desc[0] for desc in cur.description]
        rows = cur.fetchall()
    return pd.DataFrame(rows, columns=columns)


def export_postgres_to_csv() -> dict[str, Path]:
    CSV_DIR.mkdir(parents=True, exist_ok=True)
    csv_paths = {}

    conn = get_connection()
    try:
        for table in TABLES:
            df = fetch_table(conn, table)
            out_path = CSV_DIR / f"{table}.csv"
            df.to_csv(out_path, index=False)
            size_kb = out_path.stat().st_size / 1024
            csv_paths[table] = out_path
            print(f"  [OK] {table}: {len(df):,} рядків -> {out_path.relative_to(ROOT_DIR)} ({size_kb:.1f} KB)")
    finally:
        conn.close()

    return csv_paths


def benchmark_codecs(orders_csv: Path) -> pd.DataFrame:
    print("\nПорівняння кодеків стиснення Parquet (таблиця orders)")
    BENCHMARK_DIR.mkdir(parents=True, exist_ok=True)

    df = pd.read_csv(orders_csv)
    csv_size_kb = orders_csv.stat().st_size / 1024
    results = []

    for codec in CODECS:
        pq_path = BENCHMARK_DIR / f"orders_{codec}.parquet"
        compression = None if codec == "none" else codec

        t0 = time.perf_counter()
        df.to_parquet(pq_path, engine="pyarrow", compression=compression, index=False)
        write_ms = (time.perf_counter() - t0) * 1000

        t0 = time.perf_counter()
        _ = pd.read_parquet(pq_path, engine="pyarrow")
        read_ms = (time.perf_counter() - t0) * 1000

        size_kb = pq_path.stat().st_size / 1024
        ratio = csv_size_kb / size_kb

        results.append(
            {
                "codec": codec,
                "size_kb": round(size_kb, 1),
                "vs_csv_ratio": round(ratio, 2),
                "write_ms": round(write_ms, 1),
                "read_ms": round(read_ms, 1),
            }
        )

    shutil.rmtree(BENCHMARK_DIR, ignore_errors=True)

    bench_df = pd.DataFrame(results)
    bench_df.to_csv(BENCHMARK_REPORT, index=False)
    print(f"  Розмір вихідного CSV: {csv_size_kb:.1f} KB\n")
    print(bench_df.to_string(index=False))
    print(f"\n  Результати збережено у {BENCHMARK_REPORT.relative_to(ROOT_DIR)}")
    return bench_df


def convert_csv_to_parquet(csv_paths: dict[str, Path]):
    if PARQUET_DIR.exists():
        shutil.rmtree(PARQUET_DIR)
    PARQUET_DIR.mkdir(parents=True, exist_ok=True)

    for table, csv_path in csv_paths.items():
        df = pd.read_csv(csv_path)

        if table == "orders":
            order_dt = pd.to_datetime(df["order_date"])
            df["order_year"] = order_dt.dt.year
            df["order_month"] = order_dt.dt.month.astype(str).str.zfill(2)

            out_dir = PARQUET_DIR / "orders"
            df.to_parquet(
                out_dir,
                engine="pyarrow",
                compression=CHOSEN_CODEC,
                partition_cols=["order_year", "order_month"],
                index=False,
            )
            part_count = len(list(out_dir.rglob("*.parquet")))
            total_kb = sum(p.stat().st_size for p in out_dir.rglob("*.parquet")) / 1024
            print(
                f"  [OK] {table}: партиційовано по order_year/order_month "
                f"({part_count} партицій, {total_kb:.1f} KB) -> {out_dir.relative_to(ROOT_DIR)}"
            )
        else:
            out_path = PARQUET_DIR / f"{table}.parquet"
            df.to_parquet(
                out_path,
                engine="pyarrow",
                compression=CHOSEN_CODEC,
                index=False,
            )
            size_kb = out_path.stat().st_size / 1024
            print(f"  [OK] {table}: {size_kb:.1f} KB -> {out_path.relative_to(ROOT_DIR)}")


def main():
    csv_paths = export_postgres_to_csv()
    benchmark_codecs(csv_paths["orders"])
    convert_csv_to_parquet(csv_paths)


if __name__ == "__main__":
    main()
