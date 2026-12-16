# Retail sales dashboard (Power BI)

A three-page Power BI report on two years of orders from a UK online gift shop: one million invoice lines,
5,851 identified customers and 4,717 products. It answers the questions a sales or category manager asks first: are we
growing, who buys from us, do they come back, and what is returned.

![Sales overview page](images/overview.png)

## What the report shows

Figures for 2011 cover 1 January to 9 December and are compared with the same days of 2010.

| Question | Answer in the report |
|---|---|
| Are we growing? | Net revenue in 2011 is £8.97M, 2.2% above last year. January to April are lower, then May (+20.6%) and September (+20.2%) bring the growth. |
| Which categories drive it? | Kitchen and dining is the largest (£2.37M, +8.1%). Bags grow fastest (+21.1%), while garden and flowers fall by 20.9%. |
| Where are the customers? | 84% of 2011 revenue comes from the UK. The Netherlands, Ireland, Germany and France lead outside it. |
| How concentrated is revenue? | The top 10% of customers bring 63% of the revenue with a customer ID. The Champions segment is 25% of customers and 71% of that revenue. |
| Do customers come back? | 72% order more than once. Of the customers who started in the first quarter of 2010, about half order again in each of the next three quarters. |
| Whom should we contact? | 814 customers are "at risk": regular buyers in the past, quiet recently, with £1.5M of revenue over the two years. |
| What is returned? | 2.0% of gross revenue in 2011. Kitchen and dining has the highest rate (2.9%), paper and stationery the lowest (0.8%). |

## Pages

**Overview** (above) - key figures, revenue by month against last year, categories, countries outside the UK.

**Customers** - new and returning customers, segments from recency and frequency scores, quarterly cohort retention.

![Customers page](images/customers.png)

**Products and returns** - top products, return rate by category, orders by weekday and hour.

![Products and returns page](images/products-and-returns.png)

## Data model

A star schema with one fact table of 1,018,705 lines.

```mermaid
flowchart LR
    D[Date] --> S[Sales]
    P[Product] --> S
    C[Customer] --> S
    K[Country] --> S
```

## Measures worth a look

The data ends on 9 December 2011, so a plain year-on-year comparison would set nine days against a full month.
`Net Revenue LY` uses only the days that have data, and stays blank when the earlier period is not covered:

```dax
Net Revenue LY =
VAR FirstDayWithData =
    CALCULATE(MIN('Date'[Date]), REMOVEFILTERS('Date'), 'Date'[Has Data] = TRUE())
VAR FirstDaySelected =
    CALCULATE(MIN('Date'[Date]), KEEPFILTERS('Date'[Has Data] = TRUE()))
VAR SameDaysLastYear =
    CALCULATETABLE(SAMEPERIODLASTYEAR('Date'[Date]), KEEPFILTERS('Date'[Has Data] = TRUE()))
RETURN
    IF(
        FirstDaySelected >= EDATE(FirstDayWithData, 12),
        CALCULATE([Net Revenue], SameDaysLastYear)
    )
```

`Retention Rate` divides the customers active in a quarter by the size of their cohort. There are 22 measures in
four display folders, each with a description that appears as a tooltip in Power BI.

## Data preparation

[`sql/prepare_data.sql`](sql/prepare_data.sql) turns the raw file (1,067,371 rows) into the star schema with DuckDB:

- keeps product lines, and leaves out postage, fees and stock corrections
- removes the nine December days that both source sheets contain, and lines entered twice
- leaves out order lines that were fully reversed on the same day, such as 80,995 pieces cancelled after 12 minutes,
  and one invoice of 60 baskets at £649.50 that was credited three minutes later
- groups products into ten categories from keywords in their names
- scores each customer from 1 to 5 on recency and frequency, and names the segment

To run it, save the two sheets of the source workbook as `raw/online_retail_II.csv` and `raw/online_retail_II2.csv`,
with dates as `dd/mm/yyyy hh:mm`.

Orders without a customer ID (14% of revenue) stay in the sales figures and are left out of the customer measures.
A cohort is the quarter of the first order in the data, so the 2009 Q4 cohort also holds earlier customers.

## Open the report

1. Download the repository (**Code > Download ZIP**) and unzip it.
2. Open `Retail Sales.pbip` in Power BI Desktop.
3. Choose **Refresh**. The data files load from this repository; pick **Anonymous** if Power BI asks how to connect.

The project is saved in the text-based PBIP format, so the model (TMDL) and the report pages (JSON) can be read
and compared on GitHub.

| Folder | Content |
|---|---|
| `Retail Sales.SemanticModel/` | Tables, relationships, measures and Power Query steps |
| `Retail Sales.Report/` | Pages, visuals and theme |
| `data/` | The star schema as CSV files |
| `sql/` | Data preparation in DuckDB SQL |
| `images/` | Report pages shown above |

## Source and licence

Data: Chen, D. (2012). *Online Retail II* [Dataset]. UCI Machine Learning Repository.
[doi.org/10.24432/C5CG6D](https://doi.org/10.24432/C5CG6D), licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The files in `data/` are derived from it as described above.

Code: MIT, see [LICENSE](LICENSE).
