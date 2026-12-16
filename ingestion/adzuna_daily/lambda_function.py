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
# Lambda Handler
# ---------------------------------------------------------------------------
def lambda_handler(event, context):
    dt_today = datetime.now(timezone.utc).strftime('%Y-%m-%d')
    target_date = event.get("target_date", dt_today)
    run_id = f"run_{int(time.time())}"

    # Unique state key per day allows safe reruns if the Lambda times out
    state_key = f"control/adzuna_daily_raw_state/dt={target_date}.json"
    state = None if event.get("reset_state") else get_s3_json(state_key)
    
    if not state:
        state = {"started_at": utc_now_iso(), "completed_pages": []}

    client = AdzunaClient(APP_ID, APP_KEY)
    raw_job_records = []

    try:
        for country in COUNTRIES:
            for query_key, query_string in SEARCH_QUERIES.items():
                
                for page in range(1, MAX_PAGES_PER_QUERY + 1):
                    state_id = f"{country}:{query_key}:p{page}"
                    if state_id in state["completed_pages"]:
                        continue

                    data = client.get(
                        f"{country}/search/{page}",
                        params={
                            "what": query_string,
                            "results_per_page": 50,
                            "max_days_old": 1,     # Only fetch jobs posted in the last 24h
                            "sort_by": "date"
                        }
                    )

                    if data is None:
                        logger.warning(f"API failed for {state_id}. Stopping execution to preserve state.")
                        break

                    results = data.get("results", [])
                    
                    for job in results:
                        raw_job_records.append({
                            "_ingestion_date": target_date,
                            "_country_searched": country,
                            "_query_key": query_key,
                            "_query_string_used": query_string,
                            "_run_id": run_id,
                            "adzuna_raw_job": job  # Complete unadulterated job payload
                        })

                    # Mark page as completed
                    state["completed_pages"].append(state_id)
                    put_s3_json(state_key, state)
                    
                    # If we got fewer than 50 results, there are no more pages for this query
                    if len(results) < 50:
                        break

    finally:
        # Save whatever we collected to the Data Lake
        if raw_job_records:
            put_s3_jsonl(
                f"raw/adzuna/daily_jobs/dt={target_date}/jobs.jsonl",
                raw_job_records
            )

    return {
        "statusCode": 200,
        "body": f"Daily Raw Ingestion complete. Calls: {client.calls_made}. Jobs saved: {len(raw_job_records)}"
    }