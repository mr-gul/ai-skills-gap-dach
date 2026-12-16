-- BQ2 (job seeker): AI share by seniority, junior postings, and median advertised pay
-- for AI vs non-AI postings, per week and country. pay_coverage must be shown next to pay.
CREATE OR REPLACE VIEW gold.v_bq2_seniority_pay_weekly AS
WITH ai AS (SELECT DISTINCT job_id FROM gold.posting_technology),
p AS (
  SELECT s.*, ai.job_id IS NOT NULL AS is_ai
  FROM gold.stg_adzuna_postings s LEFT JOIN ai ON ai.job_id = s.job_id
)
SELECT
  CAST(date_trunc('week', posting_date) AS date) AS week_start,
  country_code,
  seniority,
  COUNT(*)                                                         AS postings,
  COUNT_IF(is_ai)                                                  AS ai_postings,
  CAST(COUNT_IF(is_ai) AS double) / NULLIF(COUNT(*), 0)            AS ai_share,
  COUNT_IF(has_advertised_pay)                                     AS postings_with_pay,
  CAST(COUNT_IF(has_advertised_pay) AS double) / NULLIF(COUNT(*), 0) AS pay_coverage,
  -- weekly medians use comparable pay only (2026-12-13); the dashboard pay chart uses v_bq2_pay_pooled
  approx_percentile(CASE WHEN is_ai AND pay_comparable THEN pay_yearly_mid END, 0.5)         AS median_pay_ai,
  approx_percentile(CASE WHEN NOT is_ai AND pay_comparable THEN pay_yearly_mid END, 0.5)     AS median_pay_non_ai,
  max(pay_currency)                                                AS pay_currency
FROM p
GROUP BY 1, 2, 3
