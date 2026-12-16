# Gold layer: AI technologies and job demand in DACH

This design follows the project proposal (BQ1 to BQ4, RQ4). Redshift is blocked, so Athena tables in a Glue database named `gold` stand in for the warehouse. The gold layer **only reads** from the existing pipeline: `github_silver`, the raw Adzuna JSONL in `raw/adzuna/daily_jobs/`, and a technology list kept in CSV. It writes only to `s3://dldw-s3-team-amg/gold/` and `gold_seeds/`. The ingestion Lambdas, `TechTracker-Daily-ELT` and the silver tables stay untouched.

```
Lambdas (EventBridge) ─▶ S3 raw/ ─▶ TechTracker-Daily-ELT ─▶ github_silver
        raw/adzuna/daily_jobs/*.jsonl ──────────────┐            │
        seeds/dim_technology.csv ───────────────────┤            │  SUCCEEDED event (new rule)
                                                    ▼            ▼
                                  Lambda gold-refresh (new, Python, Athena CTAS)
                                                    ▼
                             gold: dims, curated postings, facts, one view per BQ
                                                    ▼
                                    Amazon QuickSight dashboard
```

## 1. What gets built

| Object | Grain | Source | Purpose |
|---|---|---|---|
| `raw_adzuna_jobs` (external) | raw row | `raw/adzuna/daily_jobs/dt=*/` | Read-only view of the raw JSONL. It has country, salary, description and location, none of which silver has. |
| `seed_technology` (external) | technology | `gold_seeds/dim_technology/` | The curated list of 62 technologies, with EN/DE terms and a GitHub area. |
| `dim_technology` | technology | seed | Technology, group (models, frameworks, tools, practices) and GitHub area. |
| `dim_technology_term` | term | seed | Normalised terms used for whole-word matching. |
| `dim_country` | country | static | DE, AT, CH. |
| `stg_adzuna_postings` | posting | raw Adzuna | Curated zone: deduplicated by id and by a hash of title, company and location. Adds seniority (DE/EN title rules) and yearly advertised pay (predicted pay is excluded). |
| `posting_technology` | posting × technology | stg + terms | Which technologies a posting names, with `matched_term` kept for the audit. |
| `fact_ai_demand_day` | day × country × region × seniority × technology | stg | Postings naming the technology, postings with pay, pay quartiles. |
| `fact_it_demand_day` | day × country × region × seniority | stg | The denominator: all collected postings, AI postings, pay quartiles. |
| `fact_github_activity_week` | week × GitHub area | silver | Active and tracked repos, commits, new repos, stars gained. |
| `v_bq1_tech_share_weekly`, `v_bq1_growth_8w` | | | **BQ1:** technology share of postings per week and country, and the 8-week trend. |
| `v_bq2_seniority_pay_weekly` | | | **BQ2:** AI share by seniority, junior counts, median pay for AI vs non-AI postings, pay coverage. |
| `v_bq3_activity_vs_demand`, `v_bq3_github_trend_weekly` | | | **BQ3:** GitHub trend next to the DACH demand trend per area, with a quadrant label, plus the trend since 2019. |
| `v_dq_sources_daily`, `v_dq_classifier_sample` | | | **RQ4:** rows, duplicates, countries, pay coverage and freshness per load day, plus a 100-row sample for the hand-labelled precision check. |
| *BQ4 / `fact_macro_quarter`* | | | **Not built.** OECD is not ingested yet (see section 4). |

Shares are always computed as the sum of numerators divided by the sum of denominators, as the proposal requires.

**Why GitHub is compared at the "area" level.** `github-daily-ingestion` tracks the top 20 repos for each of 19 topics (llm, rag, mcp, ai-agents and so on). It does not track individual technologies such as PyTorch or LangChain. Each technology therefore has one `github_area`. BQ1 and BQ2 work at the technology level (all 62), and BQ3 works at the area level (15 AI areas).

## 2. Deploy

These are new resources only. The script reuses the IAM role of `github-daily-ingestion`, because new IAM roles can't be created in this account.

```bash
cd gold_layer
bash infra/deploy.sh
aws lambda invoke --function-name gold-refresh --cli-read-timeout 900 out.json && cat out.json
```

Check the result in Athena:

```sql
SELECT * FROM gold.v_dq_sources_daily ORDER BY load_date DESC;
SELECT * FROM gold.v_bq1_growth_8w ORDER BY share_8w DESC;
SELECT * FROM gold.v_bq3_activity_vs_demand;
```

After that, gold refreshes after every successful `TechTracker-Daily-ELT` run. To change the technology list, edit `seeds/dim_technology.csv` and run `deploy.sh` again.

## 3. Ingestion fixes made during the gold-layer work

- **Adzuna daily lost data.** The Lambda ran twice a day and the second run overwrote `jobs.jsonl`. The deployed version (`ingestion/adzuna_daily/`) writes one part file per search and merges them at the end of each run.
- **Backfill.** `ingestion/adzuna_30d_backfill/` refetched ads still online from the last 30 days into `raw/adzuna_backfill/`, deployed with `infra/deploy_backfill.sh` on a 3-hour schedule.
- **Still open:** the Adzuna queries are English only, so German-only postings are rarely collected, and there is no "all IT postings" denominator yet. Shares are computed over collected postings, so read them as relative trends.

## 4. OECD (BQ4)

OECD is not ingested. The plan is a new, separate Lambda, `oecd-monthly-ingestion`, that runs monthly. It fetches quarterly employment rate, unemployment rate and GDP growth for DEU, AUT and CHE from the OECD Data Explorer API into `raw/oecd/`.

Gold then adds `fact_macro_quarter` and `v_bq4_ai_share_vs_macro`, which puts the AI share per quarter next to the indicators. Adzuna data only starts in Nov 2026, so BQ4 will show one or two quarters. Present it as a method demonstration.

## 5. Dashboard: one page per question

| Page | Visual | View |
|---|---|---|
| BQ1: Which AI skills are growing in my country? | Bar chart of `share_8w` by technology, coloured by the sign of `share_slope_per_week`; line chart of the weekly share for the selected technologies; country filter | `v_bq1_*` |
| BQ2: Seniority and pay | 100%-stacked bar of postings by seniority with AI share; KPI for junior postings; median pay for AI vs non-AI, with `pay_coverage` shown next to it | `v_bq2_seniority_pay_weekly` |
| BQ3: Open source vs demand | Quadrant scatter (x = `commits_slope`, y = `share_slope`) labelled by area; line chart of GitHub commit share since 2019 | `v_bq3_*` |
| BQ4: AI share vs economy | AI share per quarter next to OECD indicators, as small multiples per country | after OECD |
| Data quality | Rows per day per source, duplicates, countries per day, freshness | `v_dq_sources_daily` |

**QuickSight:** $24 per Author per month. Avoid Pro users and Q&A, which add a $250 per month account fee ([pricing](https://aws.amazon.com/quicksuite/quicksight/pricing)).
