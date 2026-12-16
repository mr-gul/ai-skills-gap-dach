"""
adzuna-30d-backfill: one-off backfill of DACH postings from the last ~30 days.

* Separate from daily ingestion: own Lambda, own state file, own raw folder.
    raw/adzuna_backfill/created_dt=YYYY-MM-DD/part-<country>-<query>-p<page>.jsonl
  Rows have the same wrapper as daily jobs (+ "_source": "backfill_30d"), grouped by
  the posting's own `created` date. Re-running a page overwrites the same file, so no duplicates.
* Quota-friendly: at most MAX_CALLS_PER_RUN calls per invocation. On HTTP 429/403 it stops
  at once (no long sleeps) and the next scheduled run resumes from the saved state.
* When every page is done it returns "finished"; then delete its schedule.

Env vars: ADZUNA_APP_ID, ADZUNA_APP_KEY (copied from the daily Lambda by the deploy commands),
optional ADZUNA_COUNTRIES (de,at,ch), MAX_DAYS_OLD (30), MAX_PAGES (10), MAX_CALLS_PER_RUN (40).
"""
import json
import logging
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import datetime, timezone

import boto3

BUCKET = os.environ.get("BUCKET_NAME", "dldw-s3-team-amg")
APP_ID = os.environ.get("ADZUNA_APP_ID", "").strip()
APP_KEY = os.environ.get("ADZUNA_APP_KEY", "").strip()
COUNTRIES = [c.strip().lower() for c in os.environ.get("ADZUNA_COUNTRIES", "de,at,ch").split(",") if c.strip()]
MAX_DAYS_OLD = int(os.environ.get("MAX_DAYS_OLD", "30"))
MAX_PAGES = int(os.environ.get("MAX_PAGES", "10"))          # up to 500 postings per query and country
MAX_CALLS_PER_RUN = int(os.environ.get("MAX_CALLS_PER_RUN", "40"))
DELAY_SEC = 2.5
API_ROOT = "https://api.adzuna.com/v1/api/jobs"
STATE_KEY = "control/adzuna_30d_backfill_state.json"
OUT_PREFIX = "raw/adzuna_backfill"

# Same search terms as adzuna-daily-ingestion, plus the all-IT category
SEARCH_QUERIES = {
    "domain_data_science": "Data Scientist",
    "domain_data_engineering": "Data Engineer",
    "domain_swe": "Software Engineer",
    "domain_ml": "Machine Learning Engineer",
    "topic_llm": "LLM",
    "topic_genai": "Generative AI",
    "topic_ai_agents": "AI Agents",
    "topic_mcp": "Model Context Protocol",
    "topic_rag": "Retrieval Augmented Generation",
    "topic_machine_learning": "Machine Learning",
    "topic_computer_vision": "Computer Vision",
    "topic_data_viz": "Data Visualization",
    "topic_nlp": "Natural Language Processing",
    "topic_cybersecurity": "Cybersecurity",
    "topic_database": "Database",
    "topic_devops": "DevOps",
}

logger = logging.getLogger()
logger.setLevel(logging.INFO)
s3 = boto3.client("s3")


class RateLimited(Exception):
    pass


def get_state():
    try:
        return json.loads(s3.get_object(Bucket=BUCKET, Key=STATE_KEY)["Body"].read())
    except s3.exceptions.NoSuchKey:
        return {"started_at": datetime.now(timezone.utc).isoformat(), "done": [], "counts": {}, "calls": 0}


def put_state(state):
    s3.put_object(Bucket=BUCKET, Key=STATE_KEY, Body=json.dumps(state, indent=1).encode(),
                  ContentType="application/json")


def adzuna_get(country, page, query):
    params = {"app_id": APP_ID, "app_key": APP_KEY, "results_per_page": 50,
              "what": query, "max_days_old": MAX_DAYS_OLD, "sort_by": "date",
              "content-type": "application/json"}
    url = f"{API_ROOT}/{country}/search/{page}?{urllib.parse.urlencode(params)}"
    req = urllib.request.Request(url, headers={"Accept": "application/json"})
    for attempt in range(3):
        time.sleep(DELAY_SEC)
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.loads(r.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            if e.code in (429, 403):
                raise RateLimited(f"HTTP {e.code}")
            if e.code >= 500 and attempt < 2:
                time.sleep(5 * (attempt + 1))
                continue
            raise
        except urllib.error.URLError:
            if attempt < 2:
                time.sleep(5 * (attempt + 1))
                continue
            raise


def write_page(country, query_key, query, page, results, run_id):
    """Group a page's postings by their created date and write one file per date."""
    by_day = defaultdict(list)
    for job in results:
        created_dt = (job.get("created") or "unknown")[:10]
        by_day[created_dt].append({
            "_ingestion_date": datetime.now(timezone.utc).strftime("%Y-%m-%d"),
            "_country_searched": country,
            "_query_key": query_key,
            "_query_string_used": query,
            "_run_id": run_id,
            "_source": "backfill_30d",
            "adzuna_raw_job": job,
        })
    for created_dt, rows in by_day.items():
        body = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows).encode("utf-8")
        s3.put_object(Bucket=BUCKET,
                      Key=f"{OUT_PREFIX}/created_dt={created_dt}/part-{country}-{query_key}-p{page}.jsonl",
                      Body=body, ContentType="application/jsonlines")


def lambda_handler(event, context):
    if not APP_ID or not APP_KEY:
        raise RuntimeError("Missing ADZUNA_APP_ID / ADZUNA_APP_KEY")
    state = get_state()
    if state.get("finished_at"):
        return {"status": "finished", "calls_total": state["calls"]}

    run_id = f"bf_{int(time.time())}"
    calls, stop_reason = 0, None
    done = set(state["done"])

    try:
        for country in COUNTRIES:
            for query_key, query in SEARCH_QUERIES.items():
                for page in range(1, MAX_PAGES + 1):
                    page_id = f"{country}:{query_key}:p{page}"
                    if page_id in done:
                        continue
                    if f"{country}:{query_key}:end" in done:
                        break
                    if calls >= MAX_CALLS_PER_RUN:
                        raise StopIteration("call budget for this run used")
                    if context and context.get_remaining_time_in_millis() < 60_000:
                        raise StopIteration("Lambda time almost up")

                    data = adzuna_get(country, page, query)
                    calls += 1
                    results = (data or {}).get("results", [])
                    if page == 1:
                        state["counts"][f"{country}:{query_key}"] = data.get("count")
                    write_page(country, query_key, query, page, results, run_id)

                    done.add(page_id)                     # mark done only after the write
                    if len(results) < 50:
                        done.add(f"{country}:{query_key}:end")
                    state["done"] = sorted(done)
                    state["calls"] += 1
                    put_state(state)
                    if len(results) < 50:
                        break
    except StopIteration as e:
        stop_reason = str(e)
    except RateLimited as e:
        stop_reason = f"rate limited ({e}); resuming next run"

    if stop_reason is None:
        state["finished_at"] = datetime.now(timezone.utc).isoformat()
    put_state(state)

    total_queries = len(COUNTRIES) * len(SEARCH_QUERIES)
    queries_done = sum(
        1 for c in COUNTRIES for q in SEARCH_QUERIES
        if f"{c}:{q}:end" in done or f"{c}:{q}:p{MAX_PAGES}" in done
    )
    result = {"status": "finished" if stop_reason is None else "in_progress",
              "calls_this_run": calls, "calls_total": state["calls"],
              "queries_done": f"{queries_done}/{total_queries}", "stopped": stop_reason}
    logger.info(result)
    return result
