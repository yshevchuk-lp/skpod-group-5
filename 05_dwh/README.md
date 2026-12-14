# DWH: Star Schema, SCD2, ETL, ролі, оркестрація

Зона відповідальності ролі **Data Warehouse / Analytics Engineer** у груповому проєкті:

| Крок проєкту | Що зроблено | Де лежить |
|---|---|---|
| 5. Моделювання DWH | Star Schema (`sales_fact`, `dim_customer`, `dim_product`, `dim_date`), SCD2 для `dim_customer`, ідемпотентне завантаження, `etl_log`, `rejected_rows`, ERD | `05_dwh/` |
| 6. Ролі та доступ | ролі `admin`, `etl_user`, `analyst`, GRANT/REVOKE, RLS (опційно), автотест прав | `06_roles_access/` |
| 7. Оркестрація | один скрипт-оркестратор: витягнути → перетворити → завантажити → оновити звітність, кожен крок пишеться в `etl_log` | `07_orchestration/` |

Вхід - OLTP-база `ecommerce_oltp` від Data Engineer (`01_oltp_postgres/`). Вихід - база `ecommerce_dwh` зі схемами `dwh` і `mart`, до якої підключається Power BI.

---

## 1. Архітектура

```mermaid
flowchart LR
    CSV[data/*.csv] -->|load_oltp.py<br/>крок 0, опційно| OLTP[(PostgreSQL<br/>ecommerce_oltp)]
    OLTP -->|1 extract_oltp<br/>REPEATABLE READ| RAW[Data Lake raw<br/>CSV по load_date]
    RAW -->|2 lake_to_parquet| PQ[Data Lake curated<br/>Parquet, zstd,<br/>orders по order_month]
    RAW -->|3 load_staging<br/>TRUNCATE + COPY| STG[(staging.*)]
    STG -->|4 data_quality| REJ[(etl.rejected_rows)]
    STG -->|5-8 dims + fact<br/>MERGE / ON CONFLICT| DWH[(dwh.*<br/>Star Schema)]
    DWH -->|9 refresh_marts| MART[(mart.*<br/>materialized views)]
    MART --> PBI[Power BI]
    DWH --> PBI
    PQ -.-> SPARK[Spark batch / streaming<br/>Data Engineer, Colab]
    ORCH{{07_orchestration/run_pipeline.py}} -. запускає і логує .-> LOG[(etl.etl_run<br/>etl.etl_log)]
```

## 2. Структура

```
05_dwh/
  sql/00_schemas.sql            схеми staging, dwh, mart, etl, security
  sql/01_etl_control.sql        etl_run, etl_log, rejected_rows
  sql/02_staging.sql            staging-копії таблиць OLTP
  sql/03_star_schema.sql        dim_date, dim_product, dim_customer (SCD2), sales_fact
  sql/04_marts.sql              dwh.v_sales + вітрини mart.* + mart.refresh_all()
  sql/etl/10_data_quality.sql   перевірки якості -> карантин
  sql/etl/20_dim_date.sql       календар
  sql/etl/21_dim_product.sql    SCD1 + рекурсивний CTE категорій
  sql/etl/22_dim_customer_scd2.sql  SCD Type 2
  sql/etl/30_sales_fact.sql     upsert факту, point-in-time lookup клієнта
  sql/checks/verify_dwh.sql     перевірки цілісності (PASS/FAIL)
  sql/checks/demo_scd2_change.sql   демо змін у джерелі для захисту
  erd/star_schema.dbml          ERD для dbdiagram.io
06_roles_access/
  roles.sql                     ролі та права в ecommerce_dwh
  oltp_read_grant.sql           право etl_user читати ecommerce_oltp
  rls_analyst.sql               Row-Level Security (опційно)
  test_roles.sql                автотест прав (PASS/FAIL)
07_orchestration/
  run_pipeline.py               оркестратор (setup / run / status / check)
```

## 3. Послідовність роботи (як виконувати)

| # | Задача | Результат, який має вийти |
|---|---|---|
| 1 | Отримати доступ до репозиторію, підтягнути код Data Engineer, підняти локально `ecommerce_oltp` (`python 01_oltp_postgres/load_oltp.py`) | в OLTP є дані в `categories`, `products`, `customers`, `orders` |
| 2 | Спроєктувати Star Schema і зерно факту (1 рядок = 1 замовлення), вирішити які атрибути клієнта SCD2, а які SCD1 | ERD (`erd/star_schema.dbml`, PNG у звіт) |
| 3 | DDL сховища: `00`–`04` | `setup` створює базу `ecommerce_dwh` без помилок |
| 4 | Перевірки якості + `rejected_rows` | брудні рядки не потрапляють у факт, видно причину |
| 5 | Виміри: `dim_date`, `dim_product`, `dim_customer` (SCD2) | повторний запуск = 0 вставок; зміна в джерелі = нова версія |
| 6 | Факт з upsert і point-in-time lookup | кількість/сума у факті = валідні рядки staging |
| 7 | Ролі `admin` / `etl_user` / `analyst` (+ RLS) | `check` показує всі PASS |
| 8 | Оркестратор, що зв'язує кроки 3–6 проєкту в один процес з `etl_log` | одна команда `run` проганяє все |
| 9 | Передати BI Developer підключення до `ecommerce_dwh` (схеми `dwh`, `mart`) | Power BI бачить таблиці |
| 10 | Скриншоти для звіту + демо на захисті (розділ 9) | |

## 4. Запуск

**Передумови:** PostgreSQL 13+ (локально або Azure Database for PostgreSQL), Python 3.10+, заповнена `ecommerce_oltp`.

Усі команди виконуються **з кореня репозиторію**.

```bash
# 1. Віртуальне середовище і залежності
python -m venv .venv
# Windows:      .venv\Scripts\activate
# macOS/Linux:  source .venv/bin/activate
pip install -r requirements.txt

# 2. Налаштування підключення (файл .env не комітиться)
cp .env.example .env          # Windows: copy .env.example .env
# відредагуйте DB_USER / DB_PASSWORD

# 3. Один раз: створити ecommerce_dwh, таблиці, вітрини, ролі
python 07_orchestration/run_pipeline.py setup
#   з Row-Level Security:  python 07_orchestration/run_pipeline.py setup --with-rls

# 4. Запуск конвеєра (з першим завантаженням OLTP)
python 07_orchestration/run_pipeline.py run --with-oltp-load

# 5. Стан і перевірки
python 07_orchestration/run_pipeline.py status
python 07_orchestration/run_pipeline.py check
```

Приклад виводу `run`:

```
== Запуск конвеєра run_id=1, as_of=2026-12-01 ==
  [0] oltp_load          SUCCESS    0.81s
  [1] extract_oltp       SUCCESS    0.02s  read=6903
  [2] lake_to_parquet    SUCCESS    0.30s  read=6903
  [3] load_staging       SUCCESS    0.07s  read=6903
  [4] data_quality       SUCCESS    0.16s  read=6903, inserted=0, updated=0, rejected=4
  [5] dim_date           SUCCESS    0.01s  read=1096, inserted=1096, updated=0, rejected=0
  [6] dim_product        SUCCESS    0.01s  read=84, inserted=84, updated=0, rejected=0
  [7] dim_customer_scd2  SUCCESS    0.02s  read=800, inserted=800, updated=0, rejected=0
  [8] sales_fact         SUCCESS    0.13s  read=5996, inserted=5996, updated=0, rejected=0
  [9] refresh_marts      SUCCESS    0.04s
== run_id=1 завершено: SUCCESS ==
```

Корисні опції `run`:
- `--as-of 2026-12-01` - бізнес-дата завантаження (з неї починаються нові SCD2-версії). За замовчуванням сьогодні. Дата не може бути раніше за вже завантажену версію - інакше крок `dim_customer_scd2` впаде із зрозумілою помилкою.
- `--only dim_customer_scd2,sales_fact` - прогнати окремі кроки (налагодження).
- `--triggered-by cron` - підпис запуску в `etl_run`.

Планування: Windows Task Scheduler / cron, наприклад щодня о 02:00:
`0 2 * * * cd /path/to/repo && .venv/bin/python 07_orchestration/run_pipeline.py run --triggered-by cron`

## 5. Як це працює

### Оркестрація і журнал
- `etl.etl_run` - один рядок на запуск, `etl.etl_log` - один рядок на крок (статус, тривалість, read/inserted/updated/rejected, details у JSON, текст помилки).
- Кожен SQL-крок виконується в **одній транзакції**: якщо впав - відкат, крок `FAILED`, решта `SKIPPED`, запуск `FAILED`. Журнал пишеться окремим з'єднанням, тому запис про помилку не зникає разом із відкатом.
- `pg_try_advisory_lock` не дає запустити два конвеєри одночасно.
- Екстракт усіх таблиць OLTP іде з одного знімка (`REPEATABLE READ`), тому orders і customers узгоджені між собою.

### Ідемпотентність
| Об'єкт | Механізм |
|---|---|
| Data Lake | перезапис файлів `load_date=<as_of>` і Parquet-партицій (`delete_matching`) |
| staging | `TRUNCATE + COPY` в одній транзакції |
| dim_date | `INSERT ... ON CONFLICT DO NOTHING` |
| dim_product | `INSERT ... ON CONFLICT (product_id) DO UPDATE ... WHERE IS DISTINCT FROM` |
| dim_customer | порівняння `scd2_hash`; нова версія лише при реальній зміні |
| sales_fact | `UNIQUE(order_id)` + `ON CONFLICT DO UPDATE ... WHERE IS DISTINCT FROM` |

Перевірка: два запуски поспіль - другий показує `inserted=0, updated=0` на всіх вимірах і факті.

### SCD Type 2 (`dwh.dim_customer`)
- SCD2-атрибути: `country`, `membership_tier`, `newsletter_subscribed`, `churned` -> при зміні стара версія закривається (`valid_to = as_of - 1`, `is_current = false`), додається нова (`valid_from = as_of`).
- SCD1-атрибути: `age`, `gender`, `acquisition_channel`, `registration_date` -> перезапис у всіх версіях.
- Перша версія клієнта має `valid_from = 1900-01-01`, щоб покривати всі історичні замовлення.
- Друга зміна в той самий день виправляє поточну версію, а не створює інтервал нульової довжини.
- Факт бере `customer_sk` версії, яка діяла **на дату замовлення** (`order_date BETWEEN valid_from AND valid_to`). Тож старі замовлення лишаються з тим тарифом клієнта, що був на момент покупки.

### Якість даних -> `etl.rejected_rows`
| Рівень | Правило | Дія |
|---|---|---|
| ERROR | порожні/дубльовані ключі, невідомий клієнт/товар, `quantity <= 0`, `unit_price <= 0`, `total < 0`, дата замовлення в майбутньому, доставка раніше замовлення | рядок не завантажується |
| WARNING | `age` поза 14..100, `customer_rating` поза 1..5, порожня країна | значення виправляється (NULL / 'Unknown'), рядок завантажується |

### Ролі
| Роль | staging | dwh | mart | etl |
|---|---|---|---|---|
| `admin` | ALL | ALL | ALL | ALL, CREATEROLE |
| `etl_user` | SELECT/INSERT/UPDATE/DELETE/TRUNCATE | SELECT/INSERT/UPDATE (**без DELETE/TRUNCATE** - історія захищена) | SELECT + `mart.refresh_all()` | SELECT/INSERT/UPDATE |
| `analyst` | - | SELECT | SELECT | - |

Це групові ролі (NOLOGIN). Людям і сервісам створюються login-ролі (паролі в git не зберігаються, виконати в pgAdmin):
```sql
CREATE ROLE etl_runner   LOGIN PASSWORD '...' IN ROLE etl_user;   -- під ним запускати конвеєр (DWH_USER/OLTP_USER у .env)
CREATE ROLE bi_analyst   LOGIN PASSWORD '...' IN ROLE analyst;    -- під ним підключається Power BI
CREATE ROLE team_admin   LOGIN PASSWORD '...' IN ROLE admin;
```
RLS (`--with-rls`): аналітик бачить у `dwh.sales_fact` лише продажі країн із `security.analyst_country_access`:
```sql
CREATE ROLE analyst_pl LOGIN PASSWORD '...' IN ROLE analyst;
INSERT INTO security.analyst_country_access VALUES ('analyst_pl', 'Poland');
```

## 6. ERD

```mermaid
erDiagram
    dim_date ||--o{ sales_fact : "order_date_key / delivery_date_key"
    dim_customer ||--o{ sales_fact : customer_sk
    dim_product ||--o{ sales_fact : product_sk
    dim_customer {
        bigint customer_sk PK
        varchar customer_id "natural key"
        varchar country "SCD2"
        varchar membership_tier "SCD2"
        boolean newsletter_subscribed "SCD2"
        boolean churned "SCD2"
        int age "SCD1"
        date valid_from
        date valid_to
        boolean is_current
    }
    dim_product {
        int product_sk PK
        int product_id "natural key"
        varchar product_name
        varchar category_name
        varchar top_category_name
        text category_path
    }
    dim_date {
        int date_key PK
        date full_date
        int year
        int quarter
        int month
        char year_month
    }
    sales_fact {
        bigint sales_sk PK
        varchar order_id UK
        int order_date_key FK
        bigint customer_sk FK
        int product_sk FK
        int quantity
        numeric total_amount_usd
        varchar order_status
    }
```
Для звіту: вставте `erd/star_schema.dbml` на https://dbdiagram.io -> Export PNG.

## 7. Для BI Developer (Power BI)

Підключення: Get Data -> PostgreSQL database, сервер з `.env`, база `ecommerce_dwh`, логін з роллю `analyst`.

| Що брати | Для чого |
|---|---|
| `dwh.sales_fact`, `dwh.dim_customer`, `dwh.dim_product`, `dwh.dim_date` | модель "зірка" в Power BI (зв'язки по `*_sk` / `date_key`), `dim_date` позначити як Date table для Time Intelligence |
| `mart.mv_revenue_monthly` | дохід по місяцях, MoM, YoY, кумулятив (готові числа для перевірки DAX) |
| `mart.mv_top_customers`, `mart.mv_top_products` | топ клієнти / товари |
| `mart.mv_sales_by_category` | продажі за категоріями з підсумками (ROLLUP) |
| `mart.v_etl_runs` | сторінка "стан конвеєра" |

Виручка = замовлення, крім скасованих і повернених (`dwh.v_sales.is_revenue`).

## 8. Git

```bash
git clone https://github.com/<owner>/skpod-group-5.git
cd skpod-group-5
git checkout -b feature/dwh-star-schema

# скопіювати в репозиторій папки 05_dwh/, 06_roles_access/, 07_orchestration/
# і файли requirements.txt, .env.example
git status                      # переконатися, що .env і data/ НЕ в списку

git add 05_dwh 06_roles_access 07_orchestration requirements.txt .env.example
git commit -m "Step 5: DWH star schema, SCD2 dim_customer, idempotent ETL, etl_log, rejected_rows"
# бажано кількома комітами, по кроку - так видно внесок:
#   "Step 6: roles admin/etl_user/analyst, RLS, role tests"
#   "Step 7: pipeline orchestrator with etl_log"
git push -u origin feature/dwh-star-schema
```
Далі на GitHub: **Compare & pull request** -> ревʼю від Team Lead -> Merge у `main`.
Комітьте зі свого GitHub-акаунта (`git config user.name` / `user.email`) - звіт про внесок можна показати командою `git shortlog -sn`.

## 9. Демо на захисті (5 хвилин)

1. `python 07_orchestration/run_pipeline.py setup` - створення сховища і ролей.
2. `python 07_orchestration/run_pipeline.py run --with-oltp-load --as-of 2026-12-01` - перше завантаження (усі кроки SUCCESS, 4 рядки в карантині).
3. Повторити ту саму команду без `--with-oltp-load` -> `inserted=0, updated=0`: **ідемпотентність**.
4. Виконати `05_dwh/sql/checks/demo_scd2_change.sql` в `ecommerce_oltp`, потім `run` (без `--as-of`, тобто сьогодні) -> `dim_customer_scd2: inserted=3, updated=4`; показати історію запитом з кінця того ж файлу: **SCD2**.
5. `SELECT * FROM etl.rejected_rows ORDER BY run_id DESC;` - **карантин** з причинами.
6. `python 07_orchestration/run_pipeline.py status` - **журнал запусків і кроків**.
7. `python 07_orchestration/run_pipeline.py check` - цілісність + **тест ролей** (усі PASS).

Чому перше завантаження з `--as-of` у минулому: так нова версія після демо-змін отримує сьогоднішню дату, і всі подальші запуски "сьогодні" проходять без конфлікту дат.
