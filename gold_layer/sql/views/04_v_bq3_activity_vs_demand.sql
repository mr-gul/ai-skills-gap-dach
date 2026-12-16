-- BQ3 (educator): per GitHub area (llm, rag, mcp, ai-agents, ...), open-source activity trend
-- next to DACH demand trend over the last 8 complete weeks, with a quadrant label.
-- Demand for an area = postings naming any technology of that area / all collected postings.
CREATE OR REPLACE VIEW gold.v_bq3_activity_vs_demand AS
WITH cw AS (SELECT CAST(date_trunc('week', current_date) AS date) AS cur),
gh AS (
  SELECT g.github_area,
         SUM(g.commits)      AS commits_8w,
         SUM(g.new_repos)    AS new_repos_8w,
         AVG(g.active_repos) AS avg_active_repos,
         regr_slope(CAST(g.commits AS double), CAST(date_diff('week', DATE '2020-01-06', g.week_start) AS double)) AS commits_slope
  FROM gold.fact_github_activity_week g CROSS JOIN cw
  WHERE g.week_start >= date_add('week', -8, cw.cur) AND g.week_start < cw.cur
  GROUP BY 1
),
dw AS (
  SELECT t.github_area, CAST(date_trunc('week', p.posting_date) AS date) AS week_start,
         COUNT(DISTINCT p.job_id) AS p
  FROM gold.stg_adzuna_postings p
  JOIN gold.posting_technology pt ON pt.job_id = p.job_id
  JOIN gold.dim_technology t ON t.technology_id = pt.technology_id
  CROSS JOIN cw
  WHERE t.github_area IS NOT NULL
    AND p.posting_date >= date_add('week', -8, cw.cur) AND p.posting_date < cw.cur
  GROUP BY 1, 2
),
iw AS (
  SELECT CAST(date_trunc('week', f.day) AS date) AS week_start, SUM(f.postings) AS p
  FROM gold.fact_it_demand_day f CROSS JOIN cw
  WHERE f.day >= date_add('week', -8, cw.cur) AND f.day < cw.cur
  GROUP BY 1
),
dm AS (
  SELECT dw.github_area,
         SUM(dw.p) AS postings_8w,
         CAST(SUM(dw.p) AS double) / NULLIF(SUM(iw.p), 0) AS share_8w,
         regr_slope(CAST(dw.p AS double) / iw.p, CAST(date_diff('week', DATE '2020-01-06', dw.week_start) AS double)) AS share_slope
  FROM dw JOIN iw ON iw.week_start = dw.week_start
  GROUP BY 1
),
areas AS (SELECT DISTINCT github_area FROM gold.dim_technology WHERE github_area IS NOT NULL)
SELECT
  a.github_area,
  COALESCE(gh.commits_8w, 0)   AS commits_8w,
  COALESCE(gh.new_repos_8w, 0) AS new_repos_8w,
  gh.avg_active_repos,
  gh.commits_slope,
  COALESCE(dm.postings_8w, 0)  AS postings_8w,
  dm.share_8w,
  dm.share_slope,
  CASE
    WHEN gh.commits_slope > 0 AND dm.share_slope > 0 THEN 'Rising activity and rising demand'
    WHEN gh.commits_slope > 0 AND COALESCE(dm.share_slope, 0) <= 0 THEN 'Activity without demand'
    WHEN COALESCE(gh.commits_slope, 0) <= 0 AND dm.share_slope > 0 THEN 'Demand without activity'
    ELSE 'Flat or falling'
  END AS quadrant
FROM areas a
LEFT JOIN gh ON gh.github_area = a.github_area
LEFT JOIN dm ON dm.github_area = a.github_area
