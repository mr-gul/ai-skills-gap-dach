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
# Hardcoded default to DACH region as requested
COUNTRIES = [c.strip().lower() for c in os.environ.get("ADZUNA_COUNTRIES", "de,at,ch").split(",") if c.strip()]
START_DATE = date.fromisoformat(os.environ.get("COMMIT_START_DATE", "2019-01-01"))

RATE_LIMIT_DELAY_SEC = 2.5
API_ROOT = "https://api.adzuna.com/v1/api/jobs"

logger = logging.getLogger()
logger.setLevel(logging.INFO)
s3 = boto3.client('s3')

# ---------------------------------------------------------------------------
# Taxonomy: Used strictly for searching the API
# ---------------------------------------------------------------------------
SEARCH_QUERIES = {
    # Broad tech domains
    "domain_data_science": "Data Scientist",
    "domain_data_engineering": "Data Engineer",
    "domain_swe": "Software Engineer",
    "domain_ml": "Machine Learning Engineer",
    
    # Specific Topics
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

def months_since_start(start: date) -> int:
    today = datetime.now(timezone.utc).date()
    return max(12, (today.year - start.year) * 12 + (today.month - start.month) + 1)

def get_s3_json(key, default=None):
    try:
        resp = s3.get_object(Bucket=BUCKET_NAME, Key=key)
        return json.loads(resp['Body'].read().decode('utf-8'))
    except s3.exceptions.NoSuchKey:
        return default
    except Exception as e:
        logger.error(f"Error reading s3://{BUCKET_NAME}/{key}: {e}")
        return default

def put_s3_json(key, body_dict):
    s3.put_object(
        Bucket=BUCKET_NAME,
        Key=key,
        Body=json.dumps(body_dict, ensure_ascii=False, indent=2).encode('utf-8'),
        ContentType='application/json'
    )

def put_s3_jsonl(key, rows):
    if not rows: return
    body = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
    s3.put_object(
        Bucket=BUCKET_NAME,
        Key=key,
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

    def get(self, endpoint, params=None, attempts=4):
        base_url = f"{API_ROOT}/{endpoint.lstrip('/')}"
        query_params = {"app_id": self.app_id, "app_key": self.app_key, "content-type": "application/json"}
        if params:
            query_params.update({k: v for k, v in params.items() if v is not None})
        
        url = f"{base_url}?{urllib.parse.urlencode(query_params)}"
        req = urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": "github-vs-jobs-research/1.0"})

        for attempt in range(attempts):
            time.sleep(RATE_LIMIT_DELAY_SEC)
            try:
                with urllib.request.urlopen(req, timeout=30) as response:
                    self.calls_made += 1
                    return json.loads(response.read().decode('utf-8'))
            except urllib.error.HTTPError as e:
                if e.code in (429, 403):
                    wait_s = 60 * (attempt + 1)
                    logger.warning(f"Adzuna rate limit (HTTP {e.code}). Sleeping {wait_s}s...")
                    time.sleep(wait_s)
                    continue
                if e.code >= 500 and attempt < attempts - 1:
                    time.sleep(2 ** (attempt + 1))
                    continue
                logger.error(f"Adzuna API error {e.code} on {endpoint}")
                return None
            except urllib.error.URLError as e:
                if attempt < attempts - 1:
                    time.sleep(2 ** (attempt + 1))
                    continue
                logger.error(f"Network error on {url}: {e.reason}")
                return None
        return None

# ---------------------------------------------------------------------------
# Lambda Handler
# ---------------------------------------------------------------------------
def lambda_handler(event, context):
    dt_today = datetime.now(timezone.utc).strftime('%Y-%m-%d')
    run_id = f"run_{int(time.time())}"

    # State tracking file explicitly for the backfill operation
    state_key = "control/adzuna_raw_history_backfill_state.json"
    state = None if event.get("reset_state") else get_s3_json(state_key)
    if not state:
        state = {"started_at": utc_now_iso(), "completed_queries": []}

    client = AdzunaClient(APP_ID, APP_KEY)
    months_back = months_since_start(START_DATE)
    raw_history_records = []

    try:
        for country in COUNTRIES:
            for query_key, query_string in SEARCH_QUERIES.items():
                
                state_id = f"{country}:{query_key}"
                if state_id in state["completed_queries"]:
                    continue

                # Fetch historical timeline data
                data = client.get(
                    f"{country}/history",
                    params={
                        "what": query_string,
                        "months": months_back
                    }
                )

                if data and "month" in data:
                    # Flatten the time-series dictionary into standard Data Lake rows
                    for ym, count_val in sorted(data["month"].items()):
                        # We remove the 2019 START_DATE check here, 
                        # just take whatever history Adzuna gives us.
                        raw_history_records.append({
                            "_ingestion_date": dt_today,
                            "_country_searched": country,
                            "_query_key": query_key,
                            "_query_string_used": query_string,
                            "_run_id": run_id,
                            "year_month": ym,
                            "adzuna_job_count": count_val
                        })
                    
                    # ONLY mark as complete if Adzuna actually returned data
                    state["completed_queries"].append(state_id)
                    put_s3_json(state_key, state)
                else:
                    logger.warning(f"Failed to get valid data for {state_id}. Stopping execution to preserve state.")
                    # Break out of the loop completely so Lambda finishes.
                    # The next time you run it, it will pick up right here.
                    break
                    
    finally:
        # Write to the Data Lake Raw Zone partitioned exactly as "dt=backfill"
        if raw_history_records:
            put_s3_jsonl(
                "raw/adzuna/history/dt=backfill/history.jsonl",
                raw_history_records
            )

    return {
        "statusCode": 200,
        "body": f"Historical Raw Ingestion complete. Calls made: {client.calls_made}. Rows saved: {len(raw_history_records)}"
    }