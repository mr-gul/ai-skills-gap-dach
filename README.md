# AI skills gap in the DACH region

An automated AWS data pipeline that compares the technology skills developers are **building and using** (GitHub activity, Stack Overflow Developer Survey) with the skills employers are **hiring for** (Adzuna job postings in Germany, Austria and Switzerland). The goal is to make the gap between tech development and job-market demand visible for job seekers, schools and other stakeholders.

## Architecture

```mermaid
flowchart LR
    subgraph SRC["🌐 Sources"]
        GH["GitHub API<br/>top repos per AI topic"]
        AZ["Adzuna API<br/>job ads DE · AT · CH"]
        SO["Stack Overflow<br/>Developer Survey 2022–2025"]
    end

    subgraph ING["⏰ Ingestion · EventBridge + Lambda"]
        L1["github-daily-ingestion<br/><i>daily 01:00 UTC</i>"]
        L2["adzuna-daily-ingestion<br/><i>daily 05:00 UTC</i>"]
        L3["adzuna-30d-backfill<br/><i>every 3 h, one-off</i>"]
        L4["load_survey.sh<br/><i>one-off</i>"]
    end

    subgraph BRONZE["🥉 Bronze · S3 raw/"]
        R1[("raw/repositories<br/>raw/commits<br/>raw/daily_repo_activity")]
        R2[("raw/adzuna/daily_jobs<br/>raw/adzuna_backfill")]
        R3[("curated/stackoverflow_survey")]
    end

    subgraph SILVER["🥈 Silver · Glue + Athena"]
        SF{{"Step Functions<br/>TechTracker-Daily-ELT<br/><i>daily 12:00 UTC</i>"}}
        S1[("github_silver<br/>repositories · commits<br/>daily_repo_activity · silver_adzuna_jobs")]
    end

    subgraph GOLD["🥇 Gold · Athena CTAS"]
        GR["gold-refresh Lambda<br/><i>after each successful ELT run</i>"]
        G1[("gold<br/>dims · stg_adzuna_postings<br/>facts · one view per question")]
    end

    DASH["📊 Amazon QuickSight<br/>AI Technologies & Job Demand DACH"]

    GH --> L1 --> R1
    AZ --> L2 & L3
    L2 & L3 --> R2
    SO --> L4 --> R3

    R1 -- "crawler + INSERT" --> SF
    R2 -- "crawler + INSERT" --> SF
    SF --> S1
    SF -. "SUCCEEDED event" .-> GR

    S1 -- "GitHub activity" --> GR
    R2 -- "postings: country, pay, seniority" --> GR
    GR --> G1
    R3 -- "survey tables (BQ5)" --> G1
    G1 --> DASH

    classDef src fill:#eef2ff,stroke:#6366f1,color:#1e1b4b
    classDef ing fill:#f1f5f9,stroke:#64748b,color:#0f172a
    classDef bronze fill:#fbe7d3,stroke:#b45309,color:#451a03
    classDef silver fill:#e5e7eb,stroke:#6b7280,color:#111827
    classDef gold fill:#fef3c7,stroke:#d97706,color:#451a03
    classDef dash fill:#dcfce7,stroke:#16a34a,color:#052e16
    class GH,AZ,SO src
    class L1,L2,L3,L4 ing
    class R1,R2,R3 bronze
    class SF,S1 silver
    class GR,G1 gold
    class DASH dash
```

| Layer | Where | Built by | Refresh |
|---|---|---|---|
| 🥉 Bronze | `s3://<bucket>/raw/` | Ingestion Lambdas (JSONL as the APIs return it) | Daily |
| 🥈 Silver | Glue database `github_silver` (Parquet) | Step Function: Glue crawlers, then Athena `INSERT` | Daily, 12:00 UTC |
| 🥇 Gold | Glue database `gold` (Parquet) | `gold-refresh` Lambda: Athena `CREATE TABLE AS` and views | After every successful ELT run |
| 📊 Dashboard | Amazon QuickSight | Reads the `gold` views through Athena | On open |

Gold reads the raw Adzuna files directly, because silver drops country, salary and description, which the business questions need.

Redshift is blocked in the course account, so Glue Data Catalog + Athena act as the warehouse. The Glue database is called `github_silver` for historical reasons, but it holds the silver tables of both sources (GitHub and Adzuna).

## Repository layout

Everything here is the code that runs in AWS (exported from the account) or was used to build the gold layer and the QuickSight dashboard.

| Folder | Contents |
|---|---|
| `ingestion/github_daily/` | Lambda `github-daily-ingestion`: top repos per AI topic, daily repo snapshots, commits and activity to `raw/` |
| `ingestion/adzuna_daily/` | Lambda `adzuna-daily-ingestion`: daily Adzuna job postings for DE, AT, CH |
| `ingestion/adzuna_historical/` | Lambda `adzuna-raw-historical-backfill`: monthly Adzuna history |
| `ingestion/adzuna_30d_backfill/` | Lambda `adzuna-30d-backfill`: refetches ads from the last 30 days to fill lost days |
| `silver/glue_crawlers.json` | Glue crawlers for raw GitHub and raw Adzuna |
| `silver/ddl/` | `SHOW CREATE TABLE/VIEW` for every table and view in `github_silver` |
| `infra/` | CloudFormation template and `deploy.sh`: deploys the whole pipeline into a new AWS account (see How to run) |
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

## How to run

The whole pipeline deploys into a fresh AWS account with one script. It creates the data lake bucket, the 5 Lambdas, the Glue databases and crawlers, the `TechTracker-Daily-ELT` Step Function, the schedules, the `gold-refresh` trigger and the silver tables.

**You need:**
- AWS CLI v2 and `zip`, with credentials for the target account (AWS CloudShell works out of the box)
- An IAM role the services can use. On AWS Academy that is `LabRole`, which the script picks by default. In an account where you can create roles, pass any role with S3, Glue, Athena, Lambda and Step Functions access as `ROLE_ARN`.
- A [GitHub token](https://github.com/settings/tokens) (no scopes needed) and an [Adzuna API key](https://developer.adzuna.com/)

**1. Deploy**

```bash
git clone https://github.com/mr-gul/ai-skills-gap-dach.git
cd ai-skills-gap-dach
export BUCKET=<new-globally-unique-bucket-name>
export GITHUB_TOKEN=... ADZUNA_APP_ID=... ADZUNA_APP_KEY=...   # or leave them out and type them when asked
bash infra/deploy.sh
```

Optional settings: `REGION` (default `us-east-1`), `STACK` (default `ai-skills-gap-dach`), `ROLE_ARN`, and `ENABLE_BACKFILL=true` to run the 30-day Adzuna catch-up every 3 hours. The schedule times are template parameters (`GitHubSchedule`, `AdzunaSchedule`, `EltSchedule`, all in UTC).

**2. Fill the lake.** From then on, everything runs daily on its own. GitHub ingestion runs at 01:00 UTC, Adzuna at 05:00 UTC, and the raw-to-silver ELT at 12:00 UTC. Gold is rebuilt after each successful ELT run. To get data right away, run the commands the script prints at the end: both ingestion Lambdas, then the Step Function. The GitHub silver step loads yesterday's partition, so GitHub silver and gold fill up from the second day.

**3. Optional: Stack Overflow survey (BQ5).** This is a one-off load:

```bash
DATA_BUCKET=$BUCKET bash stackoverflow_survey/load_survey.sh
sed -i "s/dldw-s3-team-amg/$BUCKET/g" stackoverflow_survey/athena_steps.sql
```

Then run the steps in `stackoverflow_survey/athena_steps.sql` in the Athena console.

**4. Dashboard.** Connect QuickSight to Athena (database `gold`) and build the sheets as described in [`gold_layer/dashboard/QUICKSIGHT_GUIDE.md`](gold_layer/dashboard/QUICKSIGHT_GUIDE.md).

**Remove everything:** run `aws cloudformation delete-stack --stack-name ai-skills-gap-dach`. Then empty and delete the bucket, and drop the Glue database `gold`, which `gold-refresh` created.

The scripts in `gold_layer/infra/` are the ones used to add the gold layer and the backfill to the original account, next to the existing pipeline. For a new account, use `infra/deploy.sh`.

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
