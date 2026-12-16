# AI skills gap in the DACH region

An automated AWS data pipeline that compares the technology skills developers are **building and using** (GitHub activity, DevGPT conversations, Stack Overflow Developer Survey) with the skills employers are **hiring for** (Adzuna job postings in Germany, Austria and Switzerland). The goal is to make the gap between tech development and job-market demand visible for job seekers, schools and other stakeholders.

## Architecture

```
EventBridge (daily) ─▶ Lambdas ─▶ S3 raw/                (bronze)
   github_daily · adzuna_daily · adzuna_historical · adzuna_30d_backfill
   + static DevGPT dataset, Stack Overflow survey (one-off)
                            │
                            ▼
      Step Functions "TechTracker-Daily-ELT"
      Glue crawlers + Athena INSERTs ─▶ github_silver     (silver)
      Glue job devgpt-bronze-to-silver (DevGPT)
                            │  SUCCEEDED event
                            ▼
      Lambda gold-refresh (Athena CTAS) ─▶ gold            (gold)
      dims · curated postings · facts · one view per business question
                            │
                            ▼
              Amazon QuickSight dashboard
```

Redshift is blocked in the course account, so Glue Data Catalog + Athena act as the warehouse. The Glue database is called `github_silver` for historical reasons, but it holds the silver tables of all three sources (GitHub, Adzuna, DevGPT).

## Repository layout

Everything here is the code that runs in AWS (exported from the account) or was used to build the gold layer and the QuickSight dashboard.

| Folder | Contents |
|---|---|
| `ingestion/github_daily/` | Lambda `github-daily-ingestion`: top repos per AI topic, daily repo snapshots, commits and activity to `raw/` |
| `ingestion/adzuna_daily/` | Lambda `adzuna-daily-ingestion`: daily Adzuna job postings for DE, AT, CH |
| `ingestion/adzuna_historical/` | Lambda `adzuna-raw-historical-backfill`: monthly Adzuna history |
| `ingestion/adzuna_30d_backfill/` | Lambda `adzuna-30d-backfill`: refetches ads from the last 30 days to fill lost days |
| `silver/glue_jobs/` | Glue Python shell job `devgpt-bronze-to-silver` (DevGPT JSON to silver CSV) |
| `silver/glue_crawlers.json` | Glue crawlers for raw GitHub, raw Adzuna and silver DevGPT |
| `silver/ddl/` | `SHOW CREATE TABLE/VIEW` for every table and view in `github_silver` |
| `orchestration/` | Step Functions `TechTracker-Daily-ELT` (raw to silver) and the EventBridge schedules and rule |
| `gold_layer/` | Gold layer: Athena SQL (dims, facts, one view per question), `gold-refresh` Lambda, deploy scripts, technology seed, QuickSight guide. See [`gold_layer/README.md`](gold_layer/README.md) |
| `stackoverflow_survey/` | One-off load of the Stack Overflow Developer Survey 2022 to 2025 (DACH respondents) into `gold`. See [`stackoverflow_survey/README.md`](stackoverflow_survey/README.md) |

## Schedules

| Schedule | Runs |
|---|---|
| `github-daily-1am-utc` | `github-daily-ingestion`, daily at 01:00 UTC |
| `adzuna-daily-ingestion-schedule` | `adzuna-daily-ingestion`, daily |
| `Trigger-TechTracker-ELT` | Step Function `TechTracker-Daily-ELT` (raw to silver), daily |
| rule `gold-refresh-after-silver` | `gold-refresh` Lambda after every successful ELT run |
| `adzuna-30d-backfill-every-3h` | `adzuna-30d-backfill`, every 3 hours until done |

## Business questions

- **BQ1:** Which AI technologies are growing fastest in DACH job postings?
- **BQ2:** How does AI demand differ by seniority, and is there a pay premium?
- **BQ3:** Does GitHub developer activity per area lead or lag job demand?
- **BQ5:** Which AI skills do DACH developers use (Stack Overflow survey) compared with what postings ask for?
- **RQ4:** Data quality per source and load day, plus a precision sample of the keyword classifier.

## Configuration and secrets

No credentials are stored in this repository. The Lambdas read everything from environment variables:

| Variable | Used by |
|---|---|
| `BUCKET_NAME` | ingestion Lambdas (S3 data lake bucket) |
| `GITHUB_TOKEN` | `github_daily` |
| `ADZUNA_APP_ID`, `ADZUNA_APP_KEY`, `ADZUNA_COUNTRIES` | Adzuna Lambdas |
| `BUCKET`, `GOLD_DB`, `WORKGROUP` | `gold-refresh` |

Set them in the Lambda console (or via `aws lambda update-function-configuration`). The AWS account ID is replaced with `<acct>` in every exported file.

## Dashboard

The dashboard "AI Technologies & Job Demand DACH" is built in Amazon QuickSight on the `gold` views through Athena. The build steps are in [`gold_layer/dashboard/QUICKSIGHT_GUIDE.md`](gold_layer/dashboard/QUICKSIGHT_GUIDE.md).

## Next steps

- Replace keyword matching with an LLM-based classifier (handles German postings better).
- Add macro data (BQ4) once a source is chosen.
