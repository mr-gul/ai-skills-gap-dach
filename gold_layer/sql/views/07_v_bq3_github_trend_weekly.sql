-- BQ3 long view: weekly GitHub activity per area since 2019 (from the historical backfill).
CREATE OR REPLACE VIEW gold.v_bq3_github_trend_weekly AS
SELECT
  week_start, github_area, active_repos, commits, new_repos,
  CAST(commits AS double) / NULLIF(SUM(commits) OVER (PARTITION BY week_start), 0) AS commit_share
FROM gold.fact_github_activity_week
WHERE week_start < CAST(date_trunc('week', current_date) AS date)
