-- gold.fact_ai_demand_day : postings naming a technology, per day, country, region, seniority, technology.
SELECT
  p.posting_date  AS day,
  p.country_code,
  COALESCE(p.region, 'unknown') AS region,
  p.seniority,
  pt.technology_id,
  COUNT(DISTINCT p.job_id)                                             AS postings,
  COUNT(DISTINCT CASE WHEN p.has_advertised_pay THEN p.job_id END)     AS postings_with_pay,
  approx_percentile(p.pay_yearly_mid, 0.25)                            AS pay_p25,
  approx_percentile(p.pay_yearly_mid, 0.50)                            AS pay_p50,
  approx_percentile(p.pay_yearly_mid, 0.75)                            AS pay_p75,
  CAST(current_timestamp AS timestamp)                                 AS refreshed_at
FROM gold.stg_adzuna_postings p
JOIN gold.posting_technology pt ON pt.job_id = p.job_id
GROUP BY 1, 2, 3, 4, 5
