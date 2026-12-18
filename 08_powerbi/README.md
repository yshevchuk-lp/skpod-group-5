# 08_powerbi – звітність Power BI

## Файли

| Файл | Зміст |
|---|---|
| `skpod_dashboard.pbix` | Звіт Power BI: модель, міри, 4 сторінки |
| `measures.dax` | Усі DAX-міри звіту |

## Підключення

- Джерело: PostgreSQL, сервер `localhost`, база `customers_dwh`.
- Режим: Import. Після запуску конвеєра (`python 07_orchestration/run_pipeline.py run`) дані оновлюються кнопкою Refresh.
- Таблиці: `dwh.sales_fact`, `dwh.dim_customer`, `dwh.dim_product`, `dwh.dim_date`.

## Модель

Star Schema з вимірами навколо факту, зв'язки «багато до одного», фільтр в один бік:

| Факт | Вимір | Статус |
|---|---|---|
| `sales_fact[customer_sk]` | `dim_customer[customer_sk]` | активний |
| `sales_fact[product_sk]` | `dim_product[product_sk]` | активний |
| `sales_fact[order_date_key]` | `dim_date[date_key]` | активний |
| `sales_fact[delivery_date_key]` | `dim_date[date_key]` | неактивний (role-playing date, вмикається через `USERELATIONSHIP`) |

- `dim_date` позначена як Date table (колонка `full_date`), Auto date/time вимкнено.
- Клієнти групуються за `customer_id`, а не за `customer_sk`, бо через SCD Type 2 один клієнт може мати кілька версій.
- Виручка рахується без замовлень зі статусами `Cancelled` і `Returned`, як у SQL-частині проєкту.

## DAX-міри

| Міра | Призначення |
|---|---|
| `Orders` | Кількість усіх замовлень |
| `Gross Sales` | Сума всіх замовлень |
| `Revenue` | Виручка без скасованих і повернених |
| `Revenue Orders` | Кількість замовлень, що дали виручку |
| `Avg Check` | Середній чек = Revenue / Revenue Orders |
| `Units Sold` | Продано одиниць товару |
| `Revenue PM`, `Revenue MoM %` | Виручка попереднього місяця і зміна місяць до місяця (`DATEADD`) |
| `Revenue PY`, `Revenue YoY %` | Виручка того самого періоду минулого року і зміна рік до року (`SAMEPERIODLASTYEAR`) |
| `Revenue YTD` | Виручка з початку року (`TOTALYTD`) |
| `Customer Rank`, `Product Rank` | Ранг клієнта / товару за виручкою (`RANKX`) |
| `Delivered Orders by Delivery Date` | Доставлені замовлення за датою доставки (`USERELATIONSHIP`) |
| `Revenue Scenario` | What-if: виручка при зміні цін на `Price Change` % |

## Сторінки звіту

1. **Дохід по місяцях**: слайсер року, картки (Revenue, Revenue Orders, Avg Check, Revenue YoY %, Revenue Scenario), what-if слайдер `Price Change`, графік Revenue проти Revenue PY, таблиця з MoM % і YoY %.
2. **Топ клієнти та товари**: топ-10 клієнтів і топ-10 товарів за виручкою (фільтр Top N).
3. **Продажі за категоріями**: частки груп категорій, bar chart з drill-down (група, категорія, товар), матриця категорій за роками.
4. **Деталі категорії**: сторінка drill-through за `category_name` (правий клік на категорії, Drill through).

## Контрольні значення

Міри звірено з `mart.mv_revenue_monthly`:

| Місяць | Revenue | Avg Check | MoM % | YoY % |
|---|---|---|---|---|
| 2026-03 | 34 572,51 | 123,92 | −14,22 % | −12,09 % |
| 2026-02 | 40 303,18 | 150,39 | −14,64 % | 32,09 % |
| 2026-01 | 47 215,13 | 142,64 | 12,83 % | 36,04 % |
| 2025-12 | 41 846,67 | 129,56 | 40,64 % | 21,95 % |

Загальна виручка: 2 705 285,38 USD, середній чек 125,69 USD.
