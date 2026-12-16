-- Run these in the Athena console (database: github_silver) BEFORE deploying.
-- They are read-only. Paste the results back in the thread so the gold SQL
-- can be tuned (topic names, DevGPT columns, date ranges).

-- Q1. Topic names on each side (they must match for the gap join)
SELECT 'github' AS src, lower(trim(topic)) AS topic, COUNT(*) AS n
FROM github_silver.daily_repo_activity GROUP BY 1, 2
UNION ALL
SELECT 'adzuna', lower(trim(topic)), COUNT(*)
FROM github_silver.silver_adzuna_jobs GROUP BY 1, 2
ORDER BY src, n DESC;

-- Q2. Date coverage per source
SELECT 'github' AS src, MIN(activity_date) AS min_d, MAX(activity_date) AS max_d, COUNT(*) AS rows_
FROM github_silver.daily_repo_activity
UNION ALL
SELECT 'adzuna', MIN(year_week), MAX(year_week), COUNT(*)
FROM github_silver.silver_adzuna_jobs;

-- Q3. Duplicate check: same repo/topic/day loaded by more than one run?
SELECT COUNT(*) AS dup_keys
FROM (
  SELECT activity_date, repository_id, topic, COUNT(*) AS c
  FROM github_silver.daily_repo_activity
  GROUP BY 1, 2, 3 HAVING COUNT(*) > 1
);

-- Q4. DevGPT: what are col0..col5? (5 sample rows, text truncated)
SELECT substr(col0, 1, 80) AS col0, substr(col1, 1, 80) AS col1,
       substr(col2, 1, 80) AS col2, substr(col3, 1, 80) AS col3,
       substr(col4, 1, 80) AS col4, substr(col5, 1, 80) AS col5
FROM github_silver.devgpt_prompts
LIMIT 5;
