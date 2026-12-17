# skpod-group-5

Груповий проєкт із дисципліни **«Сховища, канали передачі та обробки даних»** (НУ «Львівська політехніка», група ПМІД-11).

Наскрізний конвеєр обробки даних інтернет-магазину: від транзакційної бази PostgreSQL (OLTP) через Data Lake (CSV / Parquet), пакетну та потокову обробку в PySpark і сховище даних зі схемою «зірка» (SCD Type 2) до вітрин та дашбордів у Power BI.

## Команда та розподіл ролей

| Роль | Учасник | Зона відповідальності |
| --- | --- | --- |
| **Data Engineer** | Шевчук Яна | OLTP-схема, `load_oltp.py`, профайлінг, аналітичні SQL-запити, Data Lake (CSV/Parquet + бенчмарк кодеків), PySpark Batch & Structured Streaming |
| **DWH / Analytics Engineer** | Сіменцова Поліна | Star Schema, SCD Type 2, контроль якості (`rejected_rows`), ідемпотентний ETL, вітрини `mart`, ролі та RLS, оркестратор |
| **BI Developer** | Лихва Максим | Модель Power BI, DAX-міри (MoM, YoY), дашборди, drill-through / what-if |

## Структура репозиторію

```text
skpod-group-5/
├── 01_oltp_postgres/    # OLTP-схема (PostgreSQL), завантажувач CSV та профайлінг
├── 02_analytics_sql/    # Аналітичні SQL-запити (рекурсивний CTE, ROLLUP, віконні функції)
├── 03_data_lake/        # Експорт у CSV / Parquet (zstd, 75 партицій) та бенчмарк кодеків
├── 04_spark_etl/        # PySpark Batch ETL та Structured Streaming (Google Colab)
├── 05_dwh/              # Сховище даних: Star Schema, SCD Type 2, контроль якості, вітрини mart
├── 06_roles_access/     # Ролі (admin, etl_user, analyst), RLS та автотест прав доступу
├── 07_orchestration/    # Оркестратор конвеєра (setup / run / status / check)
├── 08_power_bi/         # Дашборди Power BI, DAX-формули (MoM / YoY), drill-through / what-if
├── data/                # Вихідні CSV-файли (customers, orders, product_summary)
├── star_schema.dbml     # ERD-схема сховища для dbdiagram.io
└── requirements.txt     # Python-залежності
```

## Швидкий старт

### 1. Підготовка середовища
```bash
pip install -r requirements.txt
copy .env.example .env   # вказати параметри підключення та пароль PostgreSQL
```

### 2. Запуск повного конвеєра (оркестратор)
```bash
python 07_orchestration/run_pipeline.py setup --with-rls
python 07_orchestration/run_pipeline.py run --as-of 2026-12-15
python 07_orchestration/run_pipeline.py status
python 07_orchestration/run_pipeline.py check
```

### 3. Запуск Spark (Google Colab)
Відкрити `04_spark_etl/spark_etl_and_streaming.ipynb` у Google Colab та завантажити партиційовані Parquet-файли `orders` із `data/lake/parquet/orders`.