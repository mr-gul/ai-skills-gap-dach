-- BQ2 (job seeker): median advertised yearly pay per country and seniority, AI vs non-AI,
-- pooled over all weeks (not an average of weekly medians, which small weeks distort).
-- Only comparable pay (see stg_adzuna_postings.pay_comparable). A median is shown only when
-- at least 10 postings stand behind it; rows where neither AI nor non-AI reaches 10 are left out.
-- Each country also gets an 'All levels' row over all comparable postings (any seniority).
-- sort_order puts 'All levels' first on the chart's x-axis.
CREATE OR REPLACE VIEW gold.v_bq2_pay_pooled AS
WITH ai AS (SELECT DISTINCT job_id FROM gold.posting_technology),
p AS (
  SELECT s.*, ai.job_id IS NOT NULL AS is_ai
  FROM gold.stg_adzuna_postings s LEFT JOIN ai ON ai.job_id = s.job_id
  WHERE s.pay_comparable
),
p_all AS (
  SELECT country_code, seniority, pay_currency, is_ai, pay_yearly_mid, posting_date FROM p
  UNION ALL
  SELECT country_code, 'All levels', pay_currency, is_ai, pay_yearly_mid, posting_date FROM p
),
g AS (
  SELECT
    country_code,
    seniority,
    max(pay_currency)                                               AS pay_currency,
    COUNT_IF(is_ai)                                                 AS n_pay_ai,
    COUNT_IF(NOT is_ai)                                             AS n_pay_non_ai,
    approx_percentile(CASE WHEN is_ai THEN pay_yearly_mid END, 0.5)     AS med_ai,
    approx_percentile(CASE WHEN NOT is_ai THEN pay_yearly_mid END, 0.5) AS med_non_ai,
    min(CAST(date_trunc('week', posting_date) AS date))             AS first_week_start,
    max(CAST(date_trunc('week', posting_date) AS date))             AS last_week_start
  FROM p_all
  GROUP BY 1, 2
)
SELECT
  country_code,
  seniority,
  pay_currency,
  n_pay_ai,
  n_pay_non_ai,
  CASE WHEN n_pay_ai     >= 10 THEN med_ai     END AS median_pay_ai,
  CASE WHEN n_pay_non_ai >= 10 THEN med_non_ai END AS median_pay_non_ai,
  first_week_start,
  last_week_start,
  CASE seniority
    WHEN 'All levels' THEN 0
    WHEN 'junior'     THEN 1
    WHEN 'mid'        THEN 2
    WHEN 'senior'     THEN 3
    ELSE 4
  END AS sort_order
FROM g
WHERE n_pay_ai >= 10 OR n_pay_non_ai >= 10
