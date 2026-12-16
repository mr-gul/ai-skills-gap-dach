-- gold.fact_it_demand_day : ALL collected postings (the denominator), same grain without technology.
-- NOTE: today this is the set of postings the ingestion queries return (Germany only,
-- AI-heavy queries plus domain_swe), not all IT postings. See README section "Known gaps".
WITH ai AS (SELECT DISTINCT job_id FROM gold.posting_technology)
SELECT
  p.posting_date AS day,
  p.country_code,
  COALESCE(p.region, 'unknown') AS region,
  p.seniority,
  COUNT(*)                                                              AS postings,
  COUNT_IF(ai.job_id IS NOT NULL)                                       AS ai_postings,
  COUNT_IF(p.has_advertised_pay)                                        AS postings_with_pay,
  approx_percentile(p.pay_yearly_mid, 0.25)                             AS pay_p25,
  approx_percentile(p.pay_yearly_mid, 0.50)                             AS pay_p50,
  approx_percentile(p.pay_yearly_mid, 0.75)                             AS pay_p75,
  CAST(current_timestamp AS timestamp)                                  AS refreshed_at
FROM gold.stg_adzuna_postings p
LEFT JOIN ai ON ai.job_id = p.job_id
GROUP BY 1, 2, 3, 4
