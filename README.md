# AI skills gap in the DACH region

An automated AWS data pipeline that compares the technology skills developers are **building and using** (GitHub activity, DevGPT conversations, Stack Overflow Developer Survey) with the skills employers are **hiring for** (Adzuna job postings in Germany, Austria and Switzerland). The goal is to make the gap between tech development and job-market demand visible for job seekers, schools and other stakeholders.

## Architecture

```
EventBridge (daily) ─▶ Lambdas ─▶ S3 raw/                (bronze)
   github_daily · adzuna_daily · adzuna_historical
   + static DevGPT dataset, Stack Overflow survey (one-off)
                            │
                            ▼
      Step Functions "TechTracker-Daily-ELT"
      Glue crawlers + Athena INSERTs ─▶ github_silver     (silver)
                            │  SUCCEEDED event
                            ▼
      Lambda gold-refresh (Athena CTAS) ─▶ gold            (gold)
      dims · curated postings · facts · one view per business question
                            │
                            ▼
              QuickSight  or  Streamlit dashboard
```

Redshift is blocked in the course account, so Glue Data Catalog + Athena act as the warehouse. The Glue database is called `github_silver` for historical reasons, but it holds the silver tables of all three sources (GitHub, Adzuna, DevGPT).

## Repository layout

| Folder | Contents |
|---|---|
| `ingestion/github_daily/` | Lambda: top repos per AI topic, daily repo snapshots, commits and activity to `raw/` |
| `ingestion/adzuna_daily/` | Lambda: daily Adzuna job postings for DE, AT, CH (the version running in AWS) |
| `ingestion/adzuna_historical/` | Lambda: monthly Adzuna history since 2019 (as far as the free API allows) |
| `orchestration/` | Export of the live Step Functions ELT definition (raw ▶ silver) and the EventBridge rule export |
| `gold_layer/` | Gold layer: Athena SQL (dims, facts, BQ views), `gold-refresh` Lambda, deploy/rollback scripts, seeds, dashboard. See [`gold_layer/README.md`](gold_layer/README.md) |
| `gold_layer/ingestion_fixes/` | Proposed Adzuna ingestion improvements and a 30-day backfill Lambda |
| `stackoverflow_survey/` | One-off load of the Stack Overflow Developer Survey 2022 to 2025 (DACH respondents) into `gold`. See [`stackoverflow_survey/README.md`](stackoverflow_survey/README.md) |
| `scripts/export_aws_code.sh` | Exports Lambda code, Glue jobs and crawlers, Athena DDL, Step Functions and schedules from AWS (run in CloudShell) |
| `docs/` | Project proposal |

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
| `BUCKET_NAME` | all Lambdas (S3 data lake bucket) |
| `GITHUB_TOKEN` | `github_daily` |
| `ADZUNA_APP_ID`, `ADZUNA_APP_KEY`, `ADZUNA_COUNTRIES` | Adzuna Lambdas |

Set them in the Lambda console (or via `aws lambda update-function-configuration`). Account IDs are left as placeholders such as `<acct>` in the deploy scripts.

## Running the dashboard locally

```bash
pip install -r gold_layer/dashboard/requirements.txt
streamlit run gold_layer/dashboard/streamlit_app.py
```

It needs AWS credentials with Athena read access to the `gold` database.

## Next steps

- Replace keyword matching with an LLM-based classifier (handles German postings better).
- Add macro data (BQ4) once a source is chosen.
