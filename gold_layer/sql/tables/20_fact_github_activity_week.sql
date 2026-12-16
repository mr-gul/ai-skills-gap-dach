-- gold.fact_github_activity_week : supply side per week and GitHub area (global; GitHub has no country).
-- github-daily-ingestion tracks the top repos for 19 canonical topics (llm, rag, mcp, ...);
-- silver daily_repo_activity.topic and repositories.discovered_topics hold those topics.
-- dim_technology.github_area links each AI technology to one of them, so BQ3 compares at area level.
WITH areas AS (
  SELECT DISTINCT github_area FROM gold.dim_technology WHERE github_area IS NOT NULL
),
repo_area AS (
  SELECT DISTINCT repository_id, lower(trim(topic)) AS github_area
  FROM github_silver.daily_repo_activity WHERE topic IS NOT NULL
  UNION
  SELECT DISTINCT r.repository_id, lower(trim(x))
  FROM github_silver.repositories r CROSS JOIN UNNEST(r.discovered_topics) AS u(x)
),
repo_area_ai AS (
  SELECT ra.* FROM repo_area ra JOIN areas a ON a.github_area = ra.github_area
),
repo_day AS (       -- MAX removes rows loaded twice and rows repeated once per topic
  SELECT activity_date, repository_id,
         MAX(COALESCE(commit_count, 0)) AS commits,
         MAX(stargazers_count)          AS stars
  FROM github_silver.daily_repo_activity
  WHERE activity_date IS NOT NULL
  GROUP BY 1, 2
),
repo_week AS (
  SELECT CAST(date_trunc('week', activity_date) AS date) AS week_start, repository_id,
         SUM(commits) AS commits, MAX(stars) AS stars
  FROM repo_day GROUP BY 1, 2
),
repo_week_g AS (
  SELECT *, stars - LAG(stars) OVER (PARTITION BY repository_id ORDER BY week_start) AS stars_gained
  FROM repo_week
),
created AS (
  SELECT repository_id, CAST(date_trunc('week', MIN(created_at)) AS date) AS created_week
  FROM github_silver.repositories GROUP BY 1
),
new_repos AS (
  SELECT c.created_week AS week_start, ra.github_area, COUNT(DISTINCT c.repository_id) AS new_repos
  FROM created c JOIN repo_area_ai ra ON ra.repository_id = c.repository_id
  GROUP BY 1, 2
),
activity AS (
  SELECT w.week_start, ra.github_area,
         COUNT(DISTINCT w.repository_id)                                  AS tracked_repos,
         COUNT(DISTINCT CASE WHEN w.commits > 0 THEN w.repository_id END) AS active_repos,
         CAST(SUM(w.commits) AS bigint)                                   AS commits,
         CAST(SUM(GREATEST(COALESCE(w.stars_gained, 0), 0)) AS bigint)    AS stars_gained
  FROM repo_week_g w JOIN repo_area_ai ra ON ra.repository_id = w.repository_id
  GROUP BY 1, 2
)
SELECT
  COALESCE(a.week_start, n.week_start)   AS week_start,
  COALESCE(a.github_area, n.github_area) AS github_area,
  COALESCE(a.tracked_repos, 0)           AS tracked_repos,
  COALESCE(a.active_repos, 0)            AS active_repos,
  COALESCE(a.commits, 0)                 AS commits,
  COALESCE(a.stars_gained, 0)            AS stars_gained,   -- only moves on days discovery refreshes star counts
  COALESCE(n.new_repos, 0)               AS new_repos,      -- tracked repos by creation week (top repos only)
  CAST(current_timestamp AS timestamp)   AS refreshed_at
FROM activity a
FULL OUTER JOIN new_repos n ON n.week_start = a.week_start AND n.github_area = a.github_area
