"""
gold-refresh Lambda: rebuilds the gold layer with Athena.

Reads github_silver, the raw Adzuna JSONL (through the external table gold.raw_adzuna_jobs)
and the technology seed CSV. Writes only to s3://<BUCKET>/gold/ and athena-results/gold-refresh/.
1. sql/setup/*.sql   external tables (IF NOT EXISTS)
2. sql/tables/*.sql  for each table, in file order:
        DROP TABLE IF EXISTS gold.<t> -> delete s3://<BUCKET>/gold/<t>/ -> CREATE TABLE ... AS SELECT
3. sql/views/*.sql   CREATE OR REPLACE VIEW (one per business question + data quality)
Triggered by an EventBridge rule when TechTracker-Daily-ELT finishes with SUCCEEDED,
so the existing ingestion and silver pipeline are not modified.

Manual run (all tables):   aws lambda invoke --function-name gold-refresh out.json
Manual run (some tables):  payload {"tables": ["stg_adzuna_postings", "posting_technology"]}
"""
import os
import time
from pathlib import Path

import boto3

BUCKET = os.environ.get("BUCKET", "dldw-s3-team-amg")
GOLD_DB = os.environ.get("GOLD_DB", "gold")
GOLD_PREFIX = "gold/"
WORKGROUP = os.environ.get("WORKGROUP", "primary")
OUTPUT = f"s3://{BUCKET}/athena-results/gold-refresh/"
DISABLED = {t.strip() for t in os.environ.get("DISABLED_TABLES", "").split(",") if t.strip()}

SQL_DIR = Path(__file__).parent / "sql"
SETUP_DIR = SQL_DIR / "setup"    # CREATE EXTERNAL TABLE IF NOT EXISTS ... (run as-is, idempotent)
TABLES_DIR = SQL_DIR / "tables"  # SELECT bodies, wrapped in CTAS; file 10_stg_x.sql -> gold.stg_x
VIEWS_DIR = SQL_DIR / "views"    # CREATE OR REPLACE VIEW ... (run as-is)


def table_name(sql_file: Path) -> str:
    return sql_file.stem.split("_", 1)[1]


athena = boto3.client("athena")
s3 = boto3.client("s3")


def run_query(sql: str, timeout_s: int = 240) -> str:
    qid = athena.start_query_execution(
        QueryString=sql,
        WorkGroup=WORKGROUP,
        ResultConfiguration={"OutputLocation": OUTPUT},
    )["QueryExecutionId"]
    deadline = time.time() + timeout_s
    while True:
        status = athena.get_query_execution(QueryExecutionId=qid)["QueryExecution"]["Status"]
        state = status["State"]
        if state == "SUCCEEDED":
            return qid
        if state in ("FAILED", "CANCELLED"):
            raise RuntimeError(f"Athena {state} ({qid}): {status.get('StateChangeReason')}\n{sql[:500]}")
        if time.time() > deadline:
            athena.stop_query_execution(QueryExecutionId=qid)
            raise TimeoutError(f"Athena query {qid} took longer than {timeout_s}s")
        time.sleep(2)


def delete_prefix(prefix: str) -> int:
    # Hard guard: never delete outside gold/
    if not prefix.startswith(GOLD_PREFIX) or prefix == GOLD_PREFIX:
        raise ValueError(f"Refusing to delete prefix {prefix!r}")
    deleted = 0
    paginator = s3.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=BUCKET, Prefix=prefix):
        keys = [{"Key": o["Key"]} for o in page.get("Contents", [])]
        if keys:
            s3.delete_objects(Bucket=BUCKET, Delete={"Objects": keys, "Quiet": True})
            deleted += len(keys)
    return deleted


def load_sql(sql_file: Path) -> str:
    return sql_file.read_text().strip().rstrip(";")


def rebuild(table: str, sql_file: Path) -> dict:
    t0 = time.time()
    prefix = f"{GOLD_PREFIX}{table}/"
    run_query(f"DROP TABLE IF EXISTS {GOLD_DB}.{table}")
    removed = delete_prefix(prefix)
    run_query(
        f"CREATE TABLE {GOLD_DB}.{table}\n"
        f"WITH (format = 'PARQUET', write_compression = 'SNAPPY', "
        f"external_location = 's3://{BUCKET}/{prefix}')\n"
        f"AS\n{load_sql(sql_file)}"
    )
    return {"table": table, "old_objects_removed": removed, "seconds": round(time.time() - t0, 1)}


def handler(event, context):
    event = event or {}
    run_query(f"CREATE DATABASE IF NOT EXISTS {GOLD_DB} LOCATION 's3://{BUCKET}/{GOLD_PREFIX}'")

    for f in sorted(SETUP_DIR.glob("*.sql")):
        run_query(load_sql(f))

    files = sorted(TABLES_DIR.glob("*.sql"))   # numeric prefixes give the dependency order
    wanted = set(event.get("tables") or [table_name(f) for f in files])
    results, skipped = [], []
    for f in files:
        t = table_name(f)
        if t not in wanted:
            continue
        if t in DISABLED:
            skipped.append(t)
            continue
        results.append(rebuild(t, f))
        print(results[-1])

    views = []
    for f in sorted(VIEWS_DIR.glob("*.sql")):
        run_query(load_sql(f))
        views.append(f.stem)

    return {"status": "ok", "rebuilt": results, "skipped": skipped, "views": views}
