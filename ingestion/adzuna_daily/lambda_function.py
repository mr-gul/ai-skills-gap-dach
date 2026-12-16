import os
import json
import time
import logging
import urllib.request
import urllib.parse
import urllib.error
from datetime import datetime, timezone, date
import boto3

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
BUCKET_NAME = os.environ.get("BUCKET_NAME", "dldw-s3-team-amg")
APP_ID = os.environ.get("ADZUNA_APP_ID", "").strip()
APP_KEY = os.environ.get("ADZUNA_APP_KEY", "").strip()
env_countries = os.environ.get("ADZUNA_COUNTRIES", "de,at,ch")
COUNTRIES = [c.strip().lower() for c in env_countries.split(",") if c.strip()]

RATE_LIMIT_DELAY_SEC = 2.5
MAX_PAGES_PER_QUERY = 5  # Up to 250 daily jobs per search term per country
API_ROOT = "https://api.adzuna.com/v1/api/jobs"

logger = logging.getLogger()
logger.setLevel(logging.INFO)
s3 = boto3.client('s3')

# ---------------------------------------------------------------------------
# Taxonomy: Used strictly for searching the API
# ---------------------------------------------------------------------------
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
    "topic_devops": "DevOps"
}

# ---------------------------------------------------------------------------
# S3 & Helper Functions
# ---------------------------------------------------------------------------
def utc_now_iso():
    return datetime.now(timezone.utc).isoformat()

def get_s3_json(key, default=None):
    try:
        resp = s3.get_object(Bucket=BUCKET_NAME, Key=key)
        return json.loads(resp['Body'].read().decode('utf-8'))
    except:
        return default

def put_s3_json(key, body_dict):
    s3.put_object(
        Bucket=BUCKET_NAME, Key=key, 
        Body=json.dumps(body_dict, ensure_ascii=False, indent=2).encode('utf-8'), 
        ContentType='application/json'
    )

def put_s3_jsonl(key, rows):
    if not rows: return
    body = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
    s3.put_object(
        Bucket=BUCKET_NAME, Key=key, 
        Body=body.encode('utf-8'), 
        ContentType='application/jsonlines'
    )

# ---------------------------------------------------------------------------
# Adzuna Native HTTP Client
# ---------------------------------------------------------------------------
class AdzunaClient:
    def __init__(self, app_id, app_key):
        if not app_id or not app_key:
            raise RuntimeError("Missing ADZUNA_APP_ID or ADZUNA_APP_KEY")
        self.app_id = app_id
        self.app_key = app_key
        self.calls_made = 0

    def get(self, endpoint, params=None):
        query_params = {"app_id": self.app_id, "app_key": self.app_key, "content-type": "application/json"}
        if params: query_params.update(params)
        
        url = f"{API_ROOT}/{endpoint.lstrip('/')}?{urllib.parse.urlencode(query_params)}"
        req = urllib.request.Request(url, headers={"Accept": "application/json"})

        for attempt in range(4):
            time.sleep(RATE_LIMIT_DELAY_SEC)
            try:
                with urllib.request.urlopen(req, timeout=30) as response:
                    self.calls_made += 1
                    return json.loads(response.read().decode('utf-8'))
            except urllib.error.HTTPError as e:
                if e.code in (429, 403):
                    time.sleep(60 * (attempt + 1))
                    continue
                logger.error(f"HTTP {e.code} on {url}")
                return None
            except Exception as e:
                logger.error(f"Error on {url}: {e}")
                continue
        return None

# ---------------------------------------------------------------------------
# Lambda Handler  (PROPOSED FIX - see gold_layer/README.md section 3)
#  * Saves after EVERY query, so a timeout no longer loses the day's jobs.
#    Parts go to raw/adzuna_daily_jobs_parts/dt=.../; the same merged
#    raw/adzuna/daily_jobs/dt=.../jobs.jsonl as before is rewritten after each
#    query, so silver keeps reading exactly the same file and format.
#  * A query is marked done only after its jobs are saved.
#  * Stores Adzuna's total `count` per query, plus two denominator calls per
#    country (category it-jobs): new in the last day, and all open postings.
#    -> raw/adzuna_daily_counts/dt=.../counts.jsonl   (+6 API calls per day)
#  * Stops cleanly when less than 90 s of Lambda time is left; the next
#    invocation for the same date continues where this one stopped.
# ---------------------------------------------------------------------------
JOBS_PARTS_PREFIX = "raw/adzuna_daily_jobs_parts"   # outside raw/adzuna/ so silver never sees it
SAFETY_MS = 90_000


def list_keys(prefix):
    keys = []
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=BUCKET_NAME, Prefix=prefix):
        keys += [o["Key"] for o in page.get("Contents", [])]
    return keys


def rewrite_merged_jobs_file(target_date):
    """Concatenate all parts of the day into the legacy jobs.jsonl (same format as before)."""
    body = b""
    for key in sorted(list_keys(f"{JOBS_PARTS_PREFIX}/dt={target_date}/")):
        body += s3.get_object(Bucket=BUCKET_NAME, Key=key)["Body"].read()
    if body:
        s3.put_object(
            Bucket=BUCKET_NAME,
            Key=f"raw/adzuna/daily_jobs/dt={target_date}/jobs.jsonl",
            Body=body,
            ContentType="application/jsonlines",
        )


def lambda_handler(event, context):
    event = event or {}
    dt_today = datetime.now(timezone.utc).strftime('%Y-%m-%d')
    target_date = event.get("target_date", dt_today)
    run_id = f"run_{int(time.time())}"

    state_key = f"control/adzuna_daily_raw_state_v2/dt={target_date}.json"
    state = None if event.get("reset_state") else get_s3_json(state_key)
    if not state:
        state = {"started_at": utc_now_iso(), "completed_queries": [], "counts": []}

    client = AdzunaClient(APP_ID, APP_KEY)
    jobs_saved, stopped_early = 0, False

    def time_left_ok():
        return context is None or context.get_remaining_time_in_millis() > SAFETY_MS

    def save_counts():
        put_s3_jsonl(f"raw/adzuna_daily_counts/dt={target_date}/counts.jsonl", state["counts"])

    for country in COUNTRIES:
        # Denominators: all IT postings (new in the last day, and all open)
        for count_key, extra in (("all_it_new_1d", {"max_days_old": 1}), ("all_it_open", {})):
            state_id = f"{country}:{count_key}"
            if state_id in state["completed_queries"]:
                continue
            if not time_left_ok():
                stopped_early = True
                break
            data = client.get(f"{country}/search/1",
                              params={"category": "it-jobs", "results_per_page": 1, **extra})
            if data is not None:
                state["counts"].append({
                    "_ingestion_date": target_date, "_country_searched": country,
                    "_query_key": count_key, "_query_string_used": "category=it-jobs",
                    "_run_id": run_id, "count": data.get("count"),
                    "mean_salary": data.get("mean"),
                })
                state["completed_queries"].append(state_id)
                save_counts()
                put_s3_json(state_key, state)

        for query_key, query_string in SEARCH_QUERIES.items():
            state_id = f"{country}:{query_key}"
            if state_id in state["completed_queries"]:
                continue
            if not time_left_ok():
                stopped_early = True
                break

            records, failed = [], False
            for page in range(1, MAX_PAGES_PER_QUERY + 1):
                data = client.get(
                    f"{country}/search/{page}",
                    params={"what": query_string, "results_per_page": 50,
                            "max_days_old": 1, "sort_by": "date"},
                )
                if data is None:
                    failed = True
                    logger.warning(f"API failed for {state_id} page {page}; will retry next run.")
                    break
                if page == 1:
                    state["counts"].append({
                        "_ingestion_date": target_date, "_country_searched": country,
                        "_query_key": query_key, "_query_string_used": query_string,
                        "_run_id": run_id, "count": data.get("count"),
                        "mean_salary": data.get("mean"),
                    })
                results = data.get("results", [])
                for job in results:
                    records.append({
                        "_ingestion_date": target_date,
                        "_country_searched": country,
                        "_query_key": query_key,
                        "_query_string_used": query_string,
                        "_run_id": run_id,
                        "adzuna_raw_job": job,
                    })
                if len(results) < 50:
                    break

            if failed:
                continue   # not marked done -> retried by the next invocation for this date

            # Save first, then mark done
            put_s3_jsonl(f"{JOBS_PARTS_PREFIX}/dt={target_date}/part-{country}-{query_key}.jsonl", records)
            rewrite_merged_jobs_file(target_date)
            save_counts()
            jobs_saved += len(records)
            state["completed_queries"].append(state_id)
            put_s3_json(state_key, state)

        if stopped_early:
            break

    state["finished_at"] = utc_now_iso() if not stopped_early else None
    put_s3_json(state_key, state)
    total = len(COUNTRIES) * (len(SEARCH_QUERIES) + 2)
    return {
        "statusCode": 200,
        "body": (f"Calls: {client.calls_made}. Jobs saved this run: {jobs_saved}. "
                 f"Queries done: {len(state['completed_queries'])}/{total}. "
                 f"Stopped early: {stopped_early}")
    }
