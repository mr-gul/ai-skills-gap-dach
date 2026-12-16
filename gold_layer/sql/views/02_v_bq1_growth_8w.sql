-- BQ1 headline: which technologies gain share over the last 8 complete weeks (per country).
-- share_slope_per_week = linear trend of the weekly share (percentage points per week when x100).
CREATE OR REPLACE VIEW gold.v_bq1_growth_8w AS
WITH w AS (
  SELECT *
  FROM gold.v_bq1_tech_share_weekly
  WHERE is_complete_week
    AND week_start >= date_add('week', -8, CAST(date_trunc('week', current_date) AS date))
)
SELECT
  country_code,
  country_name,
  technology,
  tech_group,
  COUNT(*)                                       AS weeks_with_postings,
  SUM(tech_postings)                             AS tech_postings_8w,
  CAST(SUM(tech_postings) AS double) / NULLIF(SUM(all_postings), 0) AS share_8w,
  regr_slope(share_of_postings, CAST(date_diff('week', DATE '2020-01-06', week_start) AS double)) AS share_slope_per_week,
  min_by(share_of_postings, week_start)          AS first_week_share,
  max_by(share_of_postings, week_start)          AS last_week_share
FROM w
GROUP BY 1, 2, 3, 4
