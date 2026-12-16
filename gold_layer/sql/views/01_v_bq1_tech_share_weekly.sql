-- BQ1 (job seeker): share of postings naming each technology, per week and country.
-- Share = sum of numerators / sum of denominators (never an average of shares).
CREATE OR REPLACE VIEW gold.v_bq1_tech_share_weekly AS
WITH a AS (
  SELECT CAST(date_trunc('week', day) AS date) AS week_start, country_code, technology_id,
         SUM(postings) AS tech_postings
  FROM gold.fact_ai_demand_day GROUP BY 1, 2, 3
),
d AS (
  SELECT CAST(date_trunc('week', day) AS date) AS week_start, country_code,
         SUM(postings) AS all_postings
  FROM gold.fact_it_demand_day GROUP BY 1, 2
)
SELECT
  a.week_start,
  a.country_code,
  c.country_name,
  t.technology,
  t.tech_group,
  a.tech_postings,
  d.all_postings,
  CAST(a.tech_postings AS double) / NULLIF(d.all_postings, 0) AS share_of_postings,
  a.week_start < CAST(date_trunc('week', current_date) AS date) AS is_complete_week
FROM a
JOIN d ON d.week_start = a.week_start AND d.country_code = a.country_code
JOIN gold.dim_technology t ON t.technology_id = a.technology_id
LEFT JOIN gold.dim_country c ON c.country_code = a.country_code
