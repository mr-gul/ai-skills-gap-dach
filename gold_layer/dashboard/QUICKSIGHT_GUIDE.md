# Building the dashboard in Amazon Quick (QuickSight), step by step

Time needed: about 1 to 1.5 hours. You end up with one dashboard that has 4 sheets: BQ1, BQ2, BQ3 and Data quality.

## 0. One-time: let Quick read the bucket (5 min)

The gold views read files in `s3://dldw-s3-team-amg/` (raw, gold, gold_iceberg, gold_seeds), and Athena writes its results to `athena-results/`. Quick needs permission for both.

1. Open the profile menu (bottom left) → **Manage account** (or **Manage Quick**) → **Permissions** → **AWS resources**.
2. Tick **Amazon Athena**.
3. Under **Amazon S3**, choose **Select S3 buckets**, then tick `dldw-s3-team-amg`. Also tick **Write permission for Athena Workgroup**.
4. Save.

If you skip this, datasets fail with "insufficient permissions". ([AWS guide](https://docs.aws.amazon.com/quick/latest/userguide/create-a-data-set-athena.html))

## 1. Create 5 datasets (10 min)

Repeat these steps for each view below.

1. In the left menu, choose **Data** (under **More** if you don't see it) → **Create** → **New dataset**.
2. The first time, choose **Athena**, name it `athena-gold`, pick workgroup `primary` → **Validate connection** → **Create data source**. After that, just pick `athena-gold`.
3. Set **Catalog** to `AwsDataCatalog` and **Database** to `gold`, then choose the view → **Edit/preview data**.
4. At the top, choose **SPICE** (not Direct query). Then **Save & publish**.

| Dataset (view) | Used on sheet |
|---|---|
| `v_bq1_growth_8w` and `v_bq1_tech_share_weekly` | BQ1 |
| `v_bq2_seniority_pay_weekly` | BQ2 |
| `v_bq3_activity_vs_demand` and `v_bq3_github_trend_weekly` | BQ3 |
| `v_dq_sources_daily` | Data quality |

That's 6 datasets in total, since BQ1 and BQ3 each use 2.

**Why SPICE:** the data is tiny (a few MB) and fits easily in the free 10 GB. Charts load instantly, and your demo doesn't depend on Athena at presentation time. With Direct query, every click re-scans the raw JSON.

**Daily refresh:** open each dataset → **Refresh** → **Add new schedule** → Daily, 14:00 Europe/Zurich. That's after the ELT has run, since the ELT starts at 12:13.

## 2. Create the analysis (the editable version of the dashboard)

1. Open the `v_bq1_growth_8w` dataset → **Visualize** (or **Analyses → New analysis**). Choose **Interactive sheet**.
2. Add the other datasets: click the dataset dropdown in the **Data** pane (top left) → **Add dataset**, and add all 6.
3. Rename the sheet tabs at the bottom (double-click the tab): `BQ1 Growing AI skills`, `BQ2 Seniority & pay`, `BQ3 Open source vs demand`, `Data quality`.

**How to build any visual:** click **+ Add** (or **Add visual**), pick the chart type in **Visual types**, then drag fields from the **Data** pane into the field wells (X axis, Value, Color…). To format a number as a percent, click the field in the well → **Format** → **Percent**.

### Sheet BQ1: Which AI technologies are named in a growing share of postings?

*Calculated field (dataset `v_bq1_tech_share_weekly`):* in the Data pane choose **+ → Add calculated field**. Name it `share`, with formula `sum({tech_postings}) / sum({all_postings})`.

| Visual | Type | Fields |
|---|---|---|
| Top technologies, last 8 weeks | Horizontal bar | Y: `technology`; Value: `share_8w` (Max, as %); sort descending; filter Top 10 (from `v_bq1_growth_8w`) |
| Trend | Line | X: `week_start` (Aggregate: Week); Value: `share` (%); Color: `technology`; filter `is_complete_week` = true and `technology` = top 5 |
| Postings counted | KPI | Value: `tech_postings_8w` (Sum) |

**Country filter:** add a filter on `country_name`, then choose **… → Add to sheet** to show it as a dropdown control. Apply it to all visuals on the sheet ("Applied to: all applicable visuals").

### Sheet BQ2: AI share by seniority, junior roles, pay

Calculated fields on `v_bq2_seniority_pay_weekly`:
- `ai_share_calc` = `sum({ai_postings}) / sum({postings})`
- `pay_coverage_calc` = `sum({postings_with_pay}) / sum({postings})`

| Visual | Type | Fields |
|---|---|---|
| AI share by seniority | Vertical bar | X: `seniority`; Value: `ai_share_calc` (%) |
| Junior postings | KPI | Value: `postings` (Sum); filter `seniority` = junior |
| Postings per week by seniority | Stacked bar | X: `week_start`; Value: `postings`; Group/Color: `seniority` |
| Advertised pay, AI vs non-AI | Clustered bar | X: `seniority`; Values: `median_pay_ai` and `median_pay_non_ai` (Average) |
| Share of postings with pay | KPI | Value: `pay_coverage_calc` (%) |

Add a text box: *"Pay only where the posting states it; see coverage."* The proposal asks for this.

### Sheet BQ3: Open-source activity vs DACH demand

| Visual | Type | Fields |
|---|---|---|
| Quadrant | Scatter plot | X: `commits_slope` (Sum); Y: `share_slope` (Sum); Color: `quadrant`; Label: `github_area` |
| Detail table | Table | `github_area`, `quadrant`, `commits_8w`, `new_repos_8w`, `postings_8w`, `share_8w` (%) |
| GitHub activity since 2019 | Line | X: `week_start` (Aggregate: Month); Value: `commits` (Sum); Color: `github_area`; filter 4–6 areas |

Add a text box: *"GitHub = top tracked repos per area (global); demand = DACH postings."*

### Sheet Data quality (RQ4)

| Visual | Type | Fields |
|---|---|---|
| Rows loaded per day | Line | X: `load_date` (Day); Value: `rows_loaded` (Sum); Color: `source` |
| Last load | KPI | Value: `load_date` (Max) |
| Quality table | Table | `source`, `load_date`, `rows_loaded`, `duplicate_rows`, `countries`, `rows_with_pay` |

## 3. Publish

At the top right, choose **Publish** → name it `AI Technologies & Job Demand DACH` → **Publish dashboard**. Share it with your team under **Share** → **Share dashboard**.

## Notes for the presentation

- Adzuna history starts in Nov 2026, and the 30-day backfill extends it back to about mid-November. 8-week trends get more meaningful every week.
- Until all-IT totals are used, shares are computed against the *collected* postings, so read them as relative trends.
- BQ4 (OECD) is not in the dashboard yet.
