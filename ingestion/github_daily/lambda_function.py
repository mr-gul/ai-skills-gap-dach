import os
import json
import time
import logging
import threading
import urllib.request
import urllib.parse
import urllib.error
from datetime import datetime, timezone, date, timedelta
from concurrent.futures import ThreadPoolExecutor, as_completed

import boto3
from botocore.exceptions import ClientError

# ---------------------------------------------------------------------------
# Configuration (Defaults to your bucket: dldw-s3-team-amg)
# ---------------------------------------------------------------------------
BUCKET_NAME = os.environ.get("BUCKET_NAME", "dldw-s3-team-amg").strip()
MIN_STARS = int(os.environ.get("MIN_STARS", "100"))
TOP_N = int(os.environ.get("TOP_N_PER_TOPIC", "20"))
MAX_WORKERS = int(os.environ.get("MAX_WORKERS", "6"))
RUN_DISCOVERY = os.environ.get("RUN_DISCOVERY", "true").lower() == "true"

DEFAULT_TOPICS = (
    "llm,generative-ai,ai-agents,mcp,rag,machine-learning,agent-skills,"
    "harness,computer-vision,data-visualization,nlp,"
    "cybersecurity,context-engineering,agent-orchestration,"
    "ai-safety,database,devops,diffusion-models,reinforcement-learning"
)
TOPICS = [
    t.strip()
    for t in os.environ.get("TOPICS", DEFAULT_TOPICS).split(",")
    if t.strip()
]

API_ROOT = "https://api.github.com"
USER_AGENT = "github-research-ingestion-aws-lambda/2.2"

REGISTRY_KEY = "control/tracked_repositories.json"
DAILY_STATE_KEY = "control/daily_ingestion_state.json"

logger = logging.getLogger("github_daily_ingestion")
logger.setLevel(logging.INFO)

s3_client = boto3.client("s3")
_rate_limit_lock = threading.Lock()


# ---------------------------------------------------------------------------
# Expanded Topic Taxonomy
# ---------------------------------------------------------------------------
TOPIC_SEARCH_QUERIES = {
    "llm": [
        "topic:llm",
        "topic:llms",
        "topic:large-language-models",
        "topic:large-language-model",
        '"large language model" in:name,description',
    ],
    "generative-ai": [
        "topic:generative-ai",
        "topic:genai",
        "topic:generative-model",
        "topic:foundation-models",
        '"generative ai" in:name,description',
    ],
    "ai-agents": [
        "topic:ai-agents",
        "topic:ai-agent",
        "topic:agentic-ai",
        "topic:agentic",
        "topic:autonomous-agents",
        "topic:llm-agents",
        '"ai agents" OR "agentic ai" in:name,description',
    ],
    "mcp": [
        "topic:mcp",
        "topic:model-context-protocol",
        "topic:mcp-server",
        "topic:mcp-servers",
        "topic:mcp-client",
        '"model context protocol" in:name,description',
    ],
    "rag": [
        "topic:rag",
        "topic:retrieval-augmented-generation",
        "topic:graphrag",
        "topic:agentic-rag",
        '"retrieval augmented generation" in:name,description',
    ],
    "machine-learning": [
        "topic:machine-learning",
        "topic:deep-learning",
        "topic:ml",
        "topic:pytorch",
        "topic:scikit-learn",
    ],
    "agent-skills": [
        "topic:agent-skills",
        "topic:tool-calling",
        "topic:function-calling",
        "topic:agent-tools",
        '"agent skills" OR "tool calling" OR "function calling" in:name,description',
    ],
    "harness": [
        "topic:harness",
        "topic:test-harness",
        "topic:evaluation-harness",
        "topic:llm-evaluation",
        '"eval harness" OR "evaluation harness" OR "agent harness" in:name,description',
    ],
    "computer-vision": [
        "topic:computer-vision",
        "topic:object-detection",
        "topic:image-segmentation",
        "topic:opencv",
        "topic:vision-language-model",
    ],
    "data-visualization": [
        "topic:data-visualization",
        "topic:visualization",
        "topic:dataviz",
        "topic:charts",
        "topic:plotting",
    ],
    "nlp": [
        "topic:nlp",
        "topic:natural-language-processing",
        "topic:text-mining",
        "topic:computational-linguistics",
        "topic:transformers",
    ],
    "cybersecurity": [
        "topic:cybersecurity",
        "topic:infosec",
        "topic:information-security",
        "topic:pentesting",
        "topic:penetration-testing",
        "topic:security-tools",
    ],
    "context-engineering": [
        "topic:context-engineering",
        "topic:prompt-engineering",
        "topic:context-management",
        '"context engineering" OR "prompt engineering" in:name,description',
    ],
    "agent-orchestration": [
        "topic:agent-orchestration",
        "topic:multi-agent",
        "topic:multi-agent-systems",
        "topic:agent-framework",
        "topic:agentic-workflow",
        '"agent orchestration" OR "multi-agent framework" in:name,description',
    ],
    "ai-safety": [
        "topic:ai-safety",
        "topic:ai-alignment",
        "topic:responsible-ai",
        "topic:llm-security",
        "topic:ai-governance",
        '"ai safety" OR "ai alignment" OR "llm guardrails" in:name,description',
    ],
    "database": [
        "topic:database",
        "topic:sql",
        "topic:nosql",
        "topic:vector-database",
        "topic:postgresql",
        "topic:olap",
    ],
    "devops": [
        "topic:devops",
        "topic:kubernetes",
        "topic:docker",
        "topic:terraform",
        "topic:ci-cd",
        "topic:gitops",
    ],
    "diffusion-models": [
        "topic:diffusion-models",
        "topic:stable-diffusion",
        "topic:text-to-image",
        "topic:image-generation",
        "topic:comfyui",
    ],
    "reinforcement-learning": [
        "topic:reinforcement-learning",
        "topic:deep-reinforcement-learning",
        "topic:rlhf",
        "topic:rl",
        "topic:multi-agent-reinforcement-learning",
    ],
}


# ---------------------------------------------------------------------------
# Helpers & S3 I/O
# ---------------------------------------------------------------------------
def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def run_id() -> str:
    return utc_now().strftime("%Y%m%dT%H%M%SZ")


def get_token() -> str:
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if not token:
        raise RuntimeError(
            "Missing GitHub token. Set GITHUB_TOKEN in Lambda Environment Variables."
        )
    return token.strip()


def put_json(s3_key: str, value: dict):
    body = json.dumps(value, ensure_ascii=False, indent=2).encode("utf-8")
    s3_client.put_object(
        Bucket=BUCKET_NAME,
        Key=s3_key,
        Body=body,
        ContentType="application/json",
    )


def get_json(s3_key: str, default=None):
    try:
        resp = s3_client.get_object(Bucket=BUCKET_NAME, Key=s3_key)
        return json.loads(resp["Body"].read().decode("utf-8"))
    except ClientError as exc:
        error_code = exc.response.get("Error", {}).get("Code", "")
        if error_code in ("NoSuchKey", "404"):
            logger.warning("S3 object s3://%s/%s does not exist yet.", BUCKET_NAME, s3_key)
            return default
        # Raise AccessDenied or other errors loudly so they are never hidden!
        logger.error("Failed reading s3://%s/%s: %s", BUCKET_NAME, s3_key, exc)
        raise


def put_jsonl(s3_key: str, rows: list):
    body = "".join(
        json.dumps(row, ensure_ascii=False) + "\n" for row in rows
    ).encode("utf-8")
    s3_client.put_object(
        Bucket=BUCKET_NAME,
        Key=s3_key,
        Body=body,
        ContentType="application/x-ndjson",
    )


# ---------------------------------------------------------------------------
# GitHub API Client
# ---------------------------------------------------------------------------
def github_get(path: str, params: dict = None, attempts: int = 5):
    query_string = f"?{urllib.parse.urlencode(params)}" if params else ""
    url = f"{API_ROOT}{path}{query_string}"
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {get_token()}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": USER_AGENT,
    }

    for attempt in range(attempts):
        req = urllib.request.Request(url, headers=headers, method="GET")
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                status_code = resp.status
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                raw_bytes = resp.read()
                data = json.loads(raw_bytes.decode("utf-8")) if raw_bytes else None

                remaining = resp_headers.get("x-ratelimit-remaining")
                reset = resp_headers.get("x-ratelimit-reset")
                if remaining is not None and int(remaining) <= 2 and reset:
                    with _rate_limit_lock:
                        wait_s = max(1, int(reset) - int(time.time()) + 2)
                        if wait_s > 0:
                            logger.warning(
                                "Rate limit nearly exhausted (remaining=%s). Sleeping %ds...",
                                remaining,
                                wait_s,
                            )
                            time.sleep(wait_s)

                return status_code, data, resp_headers

        except urllib.error.HTTPError as exc:
            status_code = exc.code
            resp_headers = {k.lower(): v for k, v in exc.headers.items()}
            raw_text = exc.read().decode("utf-8", errors="replace")

            remaining = resp_headers.get("x-ratelimit-remaining")
            reset = resp_headers.get("x-ratelimit-reset")
            retry_after = resp_headers.get("retry-after")

            if status_code in (403, 429):
                body_lower = raw_text.lower()
                if (
                    status_code == 429
                    or remaining == "0"
                    or retry_after is not None
                    or "rate limit" in body_lower
                    or "abuse" in body_lower
                ):
                    with _rate_limit_lock:
                        now_epoch = int(time.time())
                        if retry_after:
                            wait_s = max(1, int(retry_after)) + 1
                        elif remaining == "0" and reset:
                            wait_s = max(1, int(reset) - now_epoch + 2)
                        else:
                            wait_s = min(65, 2 ** (attempt + 2))
                        logger.warning(
                            "Rate limited on %s (HTTP %d). Sleeping %ds...",
                            path,
                            status_code,
                            wait_s,
                        )
                        time.sleep(wait_s)
                    continue

            if status_code == 409:
                return 409, [], resp_headers

            if status_code >= 500 and attempt < attempts - 1:
                time.sleep(2 ** attempt)
                continue

            raise RuntimeError(
                f"GitHub API error {status_code} for {path}: {raw_text[:300]}"
            ) from exc

        except urllib.error.URLError as exc:
            if attempt < attempts - 1:
                time.sleep(2 ** attempt)
                continue
            raise RuntimeError(f"Network error for {path}: {exc}") from exc

    raise RuntimeError(f"Request failed after {attempts} retries: {path}")


# ---------------------------------------------------------------------------
# Step 1: Expanded Multi-Query Discovery
# ---------------------------------------------------------------------------
def expand_discovery_with_synonyms() -> dict:
    registry = get_json(REGISTRY_KEY, default={"repositories": {}})
    repositories = registry.setdefault("repositories", {})
    initial_repo_ids = set(repositories.keys())

    logger.info(
        "Starting expanded topic discovery (already tracking %d unique repos)...",
        len(initial_repo_ids),
    )

    newly_discovered_ids = set()

    for idx, canonical_topic in enumerate(TOPICS, 1):
        sub_queries = TOPIC_SEARCH_QUERIES.get(
            canonical_topic, [f"topic:{canonical_topic}"]
        )
        candidates_by_id = {}

        for sq in sub_queries:
            full_query = f"{sq} stars:>={MIN_STARS} archived:false"
            try:
                _, data, _ = github_get(
                    "/search/repositories",
                    {
                        "q": full_query,
                        "sort": "stars",
                        "order": "desc",
                        "per_page": min(100, max(TOP_N * 2, 30)),
                        "page": 1,
                    },
                )
                for item in (data or {}).get("items", []):
                    candidates_by_id[str(item["id"])] = item
            except Exception as exc:
                logger.warning(
                    "Search sub-query '%s' for topic '%s' failed: %s",
                    full_query,
                    canonical_topic,
                    exc,
                )
            time.sleep(2.1)

        if len(candidates_by_id) < TOP_N:
            for sq in sub_queries[:2]:
                fallback_query = f"{sq} stars:>=10 archived:false"
                try:
                    _, data, _ = github_get(
                        "/search/repositories",
                        {
                            "q": fallback_query,
                            "sort": "stars",
                            "order": "desc",
                            "per_page": TOP_N,
                            "page": 1,
                        },
                    )
                    for item in (data or {}).get("items", []):
                        candidates_by_id.setdefault(str(item["id"]), item)
                except Exception:
                    pass
                time.sleep(2.1)

        ranked_candidates = sorted(
            candidates_by_id.values(),
            key=lambda r: r.get("stargazers_count", 0),
            reverse=True,
        )[:TOP_N]

        new_for_this_topic = 0
        for repo in ranked_candidates:
            repo_id = str(repo["id"])
            is_brand_new = repo_id not in repositories

            entry = repositories.setdefault(
                repo_id,
                {
                    "repository_id": int(repo_id),
                    "first_discovered_at": utc_now().isoformat(),
                    "discovered_topics": [],
                },
            )
            entry["full_name"] = repo["full_name"]
            entry["html_url"] = repo.get("html_url")
            entry["description"] = repo.get("description")
            entry["language"] = repo.get("language")
            entry["created_at"] = repo.get("created_at") or entry.get("created_at")
            entry["stargazers_count"] = repo.get("stargazers_count")
            entry["forks_count"] = repo.get("forks_count")
            entry["open_issues_count"] = repo.get("open_issues_count")
            entry["discovered_topics"] = sorted(
                set(entry.get("discovered_topics", []) + [canonical_topic])
            )
            entry["last_discovered_at"] = utc_now().isoformat()

            if is_brand_new:
                newly_discovered_ids.add(repo_id)
                new_for_this_topic += 1

        logger.info(
            "[%2d/%2d] Topic '%-22s' | Pooled %3d candidates -> Top %2d selected (%2d brand-new repos)",
            idx,
            len(TOPICS),
            canonical_topic,
            len(candidates_by_id),
            len(ranked_candidates),
            new_for_this_topic,
        )

    registry["last_updated_at"] = utc_now().isoformat()
    put_json(REGISTRY_KEY, registry)

    logger.info(
        "Discovery complete: %d previously tracked + %d newly added = %d total unique repositories.",
        len(initial_repo_ids),
        len(newly_discovered_ids),
        len(repositories),
    )
    return registry


# ---------------------------------------------------------------------------
# Step 2: Fetch Raw Daily Commits for Each Tracked Repository
# ---------------------------------------------------------------------------
def fetch_daily_commits_single_repo(
    repo: dict,
    since_iso: str,
    until_iso: str,
    target_date_str: str,
    current_run_id: str,
) -> dict:
    repo_id = repo["repository_id"]
    full_name = repo["full_name"]
    encoded_name = urllib.parse.quote(full_name, safe="/")

    raw_commits = []
    page = 1
    pages_fetched = 0
    collected_iso = utc_now().isoformat()

    while True:
        status, commits, _ = github_get(
            f"/repos/{encoded_name}/commits",
            {
                "since": since_iso,
                "until": until_iso,
                "per_page": 100,
                "page": page,
            },
        )
        commits = commits or []
        pages_fetched += 1

        for item in commits:
            commit_data = item.get("commit") or {}
            author_meta = commit_data.get("author") or {}
            committer_meta = commit_data.get("committer") or {}
            github_author = item.get("author") or {}
            github_committer = item.get("committer") or {}

            raw_commits.append({
                "ingestion_date": target_date_str,
                "run_id": current_run_id,
                "repository_id": repo_id,
                "full_name": full_name,
                "discovered_topics": repo.get("discovered_topics", []),
                "sha": item.get("sha"),
                "html_url": item.get("html_url"),
                "author_name": author_meta.get("name"),
                "author_email": author_meta.get("email"),
                "author_date": author_meta.get("date"),
                "author_login": github_author.get("login"),
                "committer_name": committer_meta.get("name"),
                "committer_email": committer_meta.get("email"),
                "committer_date": committer_meta.get("date"),
                "committer_login": github_committer.get("login"),
                "message": (commit_data.get("message") or "")[:1000],
                "comment_count": commit_data.get("comment_count", 0),
                "collected_at": collected_iso,
            })

        if len(commits) < 100:
            break
        page += 1

    return {
        "repository_id": repo_id,
        "full_name": full_name,
        "pages_fetched": pages_fetched,
        "commits": raw_commits,
    }


# ---------------------------------------------------------------------------
# AWS Lambda Handler
# ---------------------------------------------------------------------------
def lambda_handler(event, context):
    event = event or {}
    current_run_id = run_id()

    if event.get("target_date"):
        target_day = date.fromisoformat(event["target_date"])
    else:
        target_day = utc_now().date() - timedelta(days=1)

    target_date_str = target_day.isoformat()
    since_dt = datetime.combine(target_day, datetime.min.time(), tzinfo=timezone.utc)
    until_dt = since_dt + timedelta(days=1)
    since_iso = since_dt.isoformat().replace("+00:00", "Z")
    until_iso = until_dt.isoformat().replace("+00:00", "Z")

    skip_discovery = bool(event.get("skip_discovery", not RUN_DISCOVERY))

    logger.info(
        "Starting Daily Raw Ingestion | run_id=%s | target_date=%s | window=[%s, %s)",
        current_run_id,
        target_date_str,
        since_iso,
        until_iso,
    )

    # 1. Load registry or run discovery.
    # AUTO-HEAL FIX: If skip_discovery is true but S3 has 0 repos, force discovery!
    if skip_discovery:
        registry = get_json(REGISTRY_KEY, default={"repositories": {}})
        repo_count = len(registry.get("repositories", {}))
        if repo_count == 0:
            logger.warning(
                "Registry s3://%s/%s was missing or empty (0 repos)! "
                "Automatically running GitHub discovery now to populate it...",
                BUCKET_NAME,
                REGISTRY_KEY,
            )
            registry = expand_discovery_with_synonyms()
        else:
            logger.info("Skipped discovery. Loaded %d repos from S3 registry.", repo_count)
    else:
        registry = expand_discovery_with_synonyms()

    repos_dict = registry.get("repositories", {})
    all_repos = [
        {
            "repository_id": int(r_id),
            "full_name": r_info["full_name"],
            "html_url": r_info.get("html_url"),
            "description": r_info.get("description"),
            "language": r_info.get("language"),
            "created_at": r_info.get("created_at"),
            "stargazers_count": r_info.get("stargazers_count"),
            "forks_count": r_info.get("forks_count"),
            "open_issues_count": r_info.get("open_issues_count"),
            "discovered_topics": r_info.get("discovered_topics", []),
            "first_discovered_at": r_info.get("first_discovered_at"),
            "last_discovered_at": r_info.get("last_discovered_at"),
            "snapshot_date": target_date_str,
            "run_id": current_run_id,
        }
        for r_id, r_info in sorted(repos_dict.items(), key=lambda x: int(x[0]))
        if r_info.get("full_name")
    ]

    # 2. Save Raw Daily Repository Metadata Snapshot to S3
    repo_snapshot_key = f"raw/repositories/dt={target_date_str}/repositories.jsonl"
    put_jsonl(repo_snapshot_key, all_repos)
    logger.info("Wrote %d repository snapshots to s3://%s/%s", len(all_repos), BUCKET_NAME, repo_snapshot_key)

    # 3. Fetch Raw Commits for the Target Day Across All Tracked Repos
    all_daily_commits = []
    repo_daily_summary = []
    total_pages = 0
    failed_repos = []

    with ThreadPoolExecutor(max_workers=MAX_WORKERS) as executor:
        future_to_repo = {
            executor.submit(
                fetch_daily_commits_single_repo,
                repo,
                since_iso,
                until_iso,
                target_date_str,
                current_run_id,
            ): repo
            for repo in all_repos
        }

        for idx, future in enumerate(as_completed(future_to_repo), 1):
            repo = future_to_repo[future]
            try:
                res = future.result()
                commits_list = res["commits"]
                total_pages += res["pages_fetched"]
                all_daily_commits.extend(commits_list)

                repo_daily_summary.append({
                    "date": target_date_str,
                    "repository_id": repo["repository_id"],
                    "full_name": repo["full_name"],
                    "discovered_topics": repo["discovered_topics"],
                    "stargazers_count": repo.get("stargazers_count"),
                    "commit_count": len(commits_list),
                    "run_id": current_run_id,
                })

                if idx % 50 == 0 or idx == len(all_repos):
                    logger.info(
                        "Progress: [%d/%d] repos scanned | %d commits collected so far",
                        idx,
                        len(all_repos),
                        len(all_daily_commits),
                    )
            except Exception as exc:
                logger.error("Failed repo %s: %s", repo["full_name"], exc)
                failed_repos.append(repo["full_name"])

    # 4. Write Raw Daily Commits & Daily Repo Commit Counts to S3
    commits_key = f"raw/commits/dt={target_date_str}/commits.jsonl"
    summary_key = f"raw/daily_repo_activity/dt={target_date_str}/repo_activity.jsonl"

    put_jsonl(commits_key, all_daily_commits)
    put_jsonl(summary_key, repo_daily_summary)

    # 5. Update Daily Control State in S3
    state_payload = {
        "job": "daily_raw_ingestion",
        "last_run_id": current_run_id,
        "last_ingested_date": target_date_str,
        "since": since_iso,
        "until": until_iso,
        "updated_at": utc_now().isoformat(),
        "total_tracked_repositories": len(all_repos),
        "total_commits_collected": len(all_daily_commits),
        "api_pages_fetched": total_pages,
        "failed_repositories_count": len(failed_repos),
        "failed_repositories": failed_repos,
        "outputs": {
            "repositories_snapshot": f"s3://{BUCKET_NAME}/{repo_snapshot_key}",
            "raw_commits": f"s3://{BUCKET_NAME}/{commits_key}",
            "daily_repo_activity": f"s3://{BUCKET_NAME}/{summary_key}",
        },
    }
    put_json(DAILY_STATE_KEY, state_payload)

    logger.info(
        "Daily ingestion finished! Wrote %d raw commits across %d repos to s3://%s/%s",
        len(all_daily_commits),
        len(all_repos),
        BUCKET_NAME,
        commits_key,
    )
    return state_payload