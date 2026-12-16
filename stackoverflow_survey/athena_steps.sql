-- Stack Overflow survey in Athena: run each step one at a time.
-- Select the step's text, click Run, wait for "Completed", then go to the next step.
-- Nothing here changes the existing tables, views or the daily pipeline.

-- ===== STEP 1: Table over the DACH respondents (one row per person) =====
CREATE EXTERNAL TABLE IF NOT EXISTS gold.so_respondents (
  response_id    string,
  country_code   string,
  main_branch    string,
  dev_type       string,
  years_code_pro string,
  work_exp       string,
  ai_select      string,
  ai_agents      string
)
PARTITIONED BY (survey_year string)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar' = ',', 'quoteChar' = '"')
LOCATION 's3://dldw-s3-team-amg/curated/stackoverflow_survey/respondents/'
TBLPROPERTIES (
  'skip.header.line.count'      = '1',
  'projection.enabled'          = 'true',
  'projection.survey_year.type'  = 'enum',
  'projection.survey_year.values'= '2022,2023,2024,2025',
  'storage.location.template'   = 's3://dldw-s3-team-amg/curated/stackoverflow_survey/respondents/survey_year=${survey_year}/'
);

-- ===== STEP 2: Table over the answers (one row per person x technology) =====
CREATE EXTERNAL TABLE IF NOT EXISTS gold.so_answers (
  response_id  string,
  country_code string,
  question     string,
  answer_kind  string,   -- 'used' = worked with it last year, 'want' = wants to work with it next year
  item         string
)
PARTITIONED BY (survey_year string)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar' = ',', 'quoteChar' = '"')
LOCATION 's3://dldw-s3-team-amg/curated/stackoverflow_survey/answers/'
TBLPROPERTIES (
  'skip.header.line.count'      = '1',
  'projection.enabled'          = 'true',
  'projection.survey_year.type'  = 'enum',
  'projection.survey_year.values'= '2022,2023,2024,2025',
  'storage.location.template'   = 's3://dldw-s3-team-amg/curated/stackoverflow_survey/answers/survey_year=${survey_year}/'
);

-- ===== STEP 3: Table over the mapping "survey answer -> our technology list" =====
CREATE EXTERNAL TABLE IF NOT EXISTS gold.seed_so_item_technology (
  item          string,
  technology_id string,
  note          string
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar' = ',', 'quoteChar' = '"')
LOCATION 's3://dldw-s3-team-amg/gold_seeds/so_item_technology/'
TBLPROPERTIES ('skip.header.line.count' = '1');

-- ===== STEP 4: Check: how many DACH developers per year? =====
-- Expect a few hundred to a few thousand per country and year.
SELECT survey_year, country_code, COUNT(*) AS respondents
FROM gold.so_respondents
GROUP BY 1, 2
ORDER BY 1, 2;

-- ===== STEP 5: View: per year, country and technology, share of developers who use / want it =====
CREATE OR REPLACE VIEW gold.v_so_ai_supply_year AS
WITH r AS (
  SELECT CAST(survey_year AS integer) AS survey_year, country_code,
         COUNT(DISTINCT response_id) AS respondents
  FROM gold.so_respondents
  GROUP BY 1, 2
),
m AS (
  SELECT DISTINCT lower(trim(item)) AS item_key, CAST(technology_id AS integer) AS technology_id
  FROM gold.seed_so_item_technology
  WHERE trim(technology_id) <> ''
),
a AS (
  SELECT CAST(x.survey_year AS integer) AS survey_year, x.country_code, m.technology_id,
         COUNT(DISTINCT CASE WHEN x.answer_kind = 'used' THEN x.response_id END) AS used_n,
         COUNT(DISTINCT CASE WHEN x.answer_kind = 'want' THEN x.response_id END) AS want_n,
         COUNT_IF(x.answer_kind = 'want') > 0                                  AS has_want_question,
         array_join(array_sort(array_agg(DISTINCT x.item)), ', ')             AS survey_answers
  FROM gold.so_answers x
  JOIN m ON m.item_key = lower(trim(x.item))
  GROUP BY 1, 2, 3
)
SELECT
  a.survey_year,
  a.country_code,
  c.country_name,
  t.technology_id,
  t.technology,
  t.tech_group,
  r.respondents,
  a.used_n,
  CASE WHEN a.has_want_question THEN a.want_n END                          AS want_n,
  CAST(a.used_n AS double) / r.respondents                                AS used_share,
  CASE WHEN a.has_want_question THEN CAST(a.want_n AS double) / r.respondents END AS want_share,
  a.survey_answers
FROM a
JOIN r ON r.survey_year = a.survey_year AND r.country_code = a.country_code
JOIN gold.dim_technology t ON t.technology_id = a.technology_id
LEFT JOIN gold.dim_country c ON c.country_code = a.country_code;

-- ===== STEP 6: View for the new question (BQ5): developers vs employers, per country =====
-- Supply = latest survey year that asked about the technology (2025 for most AI tools,
--          2024 for PyTorch / TensorFlow / scikit-learn etc., which 2025 did not ask).
-- Demand = share of collected Adzuna postings naming the technology, all days so far.
CREATE OR REPLACE VIEW gold.v_bq5_ai_skills_gap AS
WITH s AS (
  SELECT v.*, max(v.survey_year) OVER (PARTITION BY v.country_code, v.technology_id) AS latest_year
  FROM gold.v_so_ai_supply_year v
),
sup AS (SELECT * FROM s WHERE survey_year = latest_year),
dt AS (
  SELECT country_code, technology_id, SUM(postings) AS tech_postings
  FROM gold.fact_ai_demand_day
  GROUP BY 1, 2
),
dall AS (
  SELECT country_code, SUM(postings) AS all_postings, MIN(day) AS first_day, MAX(day) AS last_day
  FROM gold.fact_it_demand_day
  GROUP BY 1
),
j AS (
  SELECT
    sup.country_code, sup.country_name, sup.technology_id, sup.technology, sup.tech_group,
    sup.survey_year AS survey_year_used,
    sup.respondents, sup.used_share, sup.want_share,
    COALESCE(dt.tech_postings, 0) AS tech_postings,
    dall.all_postings, dall.first_day AS postings_from, dall.last_day AS postings_to,
    CAST(COALESCE(dt.tech_postings, 0) AS double) / NULLIF(dall.all_postings, 0) AS demand_share
  FROM sup
  LEFT JOIN dt   ON dt.country_code = sup.country_code AND dt.technology_id = sup.technology_id
  LEFT JOIN dall ON dall.country_code = sup.country_code
),
med AS (
  SELECT country_code,
         approx_percentile(used_share, 0.5)   AS used_median,
         approx_percentile(demand_share, 0.5) AS demand_median
  FROM j
  GROUP BY 1
)
SELECT
  j.*,
  j.want_share - j.used_share AS want_minus_used,   -- > 0: more developers want it than use it
  rank() OVER (PARTITION BY j.country_code ORDER BY j.used_share DESC)   AS used_rank,
  rank() OVER (PARTITION BY j.country_code ORDER BY j.demand_share DESC) AS demand_rank,
  -- "Employers ask" needs at least one posting AND a share above the country median.
  -- (Most technologies have 0 postings, so the median is often 0; ">= median" used to
  --  label technologies no employer asked for as "Employers ask".)
  CASE
    WHEN j.demand_share IS NULL                                                       THEN 'No job data for this country yet'
    WHEN j.used_share >= m.used_median AND j.demand_share > 0 AND j.demand_share > m.demand_median
                                                                                      THEN 'Many use it, employers ask for it'
    WHEN j.used_share >= m.used_median                                                THEN 'Many use it, few postings ask'
    WHEN j.demand_share > 0 AND j.demand_share > m.demand_median                      THEN 'Employers ask, few developers use it (skill gap)'
    ELSE 'Low on both'
  END AS gap_label
FROM j
JOIN med m ON m.country_code = j.country_code;

-- ===== STEP 7: Look at the result =====
SELECT country_code, technology, survey_year_used,
       round(used_share * 100, 1)   AS used_pct,
       round(want_share * 100, 1)   AS want_pct,
       round(demand_share * 100, 1) AS postings_pct,
       gap_label
FROM gold.v_bq5_ai_skills_gap
ORDER BY country_code, demand_share DESC NULLS LAST;

-- ===== STEP 8 (optional check): survey answers that are NOT mapped to a technology =====
-- Useful to spot AI tools we missed. Add them to so_item_technology.csv and re-upload it.
SELECT x.survey_year, x.question, x.item, COUNT(DISTINCT x.response_id) AS people
FROM gold.so_answers x
LEFT JOIN gold.seed_so_item_technology s ON lower(trim(s.item)) = lower(trim(x.item))
WHERE s.item IS NULL
  AND regexp_like(x.question, '^(AI|MiscTech|DevEnvs|NEWCollabTools|AgentUses)')
GROUP BY 1, 2, 3
ORDER BY 4 DESC;

