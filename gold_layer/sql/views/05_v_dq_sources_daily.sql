-- RQ4 data-quality page: completeness, duplicates and freshness per source and load day.
CREATE OR REPLACE VIEW gold.v_dq_sources_daily AS
SELECT
  'adzuna'                                                   AS source,
  CAST(dt AS date)                                           AS load_date,
  COUNT(*)                                                   AS rows_loaded,
  COUNT(DISTINCT adzuna_raw_job.id)                          AS distinct_keys,
  COUNT(*) - COUNT(DISTINCT adzuna_raw_job.id)               AS duplicate_rows,
  COUNT(DISTINCT country_searched)                           AS countries,
  COUNT_IF(adzuna_raw_job.salary_is_predicted IN ('0', 'false') AND adzuna_raw_job.salary_min > 0) AS rows_with_pay,
  date_diff('day', CAST(dt AS date), current_date)           AS days_ago
FROM gold.raw_adzuna_jobs
WHERE dt >= '2025-01-01'
GROUP BY 1, 2
UNION ALL
SELECT
  'github_daily_repo_activity',
  try_cast(dt AS date),
  COUNT(*),
  COUNT(DISTINCT CAST(repository_id AS varchar) || '|' || CAST(activity_date AS varchar) || '|' || COALESCE(topic, '')),
  COUNT(*) - COUNT(DISTINCT CAST(repository_id AS varchar) || '|' || CAST(activity_date AS varchar) || '|' || COALESCE(topic, '')),
  CAST(NULL AS bigint),
  CAST(NULL AS bigint),
  date_diff('day', try_cast(dt AS date), current_date)
FROM github_silver.daily_repo_activity
GROUP BY 1, 2
