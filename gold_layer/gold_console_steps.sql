-- Run each step below one at a time in the Athena query editor (27 steps).
-- Select the step's text, then click Run. Wait for 'Completed' before the next step.

-- ===== STEP 1: Create gold database =====
CREATE DATABASE IF NOT EXISTS gold LOCATION 's3://dldw-s3-team-amg/gold/';

-- ===== STEP 2: Setup 01_raw_adzuna_jobs =====
-- Read-only Athena view of the raw Adzuna JSONL files that ingestion already writes.
-- Ingestion is not touched; partitions are found by projection (no crawler needed).
CREATE EXTERNAL TABLE IF NOT EXISTS gold.raw_adzuna_jobs (
  ingestion_date    string,
  country_searched  string,
  query_key         string,
  query_string_used string,
  run_id            string,
  adzuna_raw_job struct<
    id:string, title:string, description:string, created:string,
    salary_min:double, salary_max:double, salary_is_predicted:string,
    contract_time:string, contract_type:string,
    location:struct<display_name:string, area:array<string>>,
    company:struct<display_name:string>,
    category:struct<tag:string, label:string>
  >
)
PARTITIONED BY (dt string)
ROW FORMAT SERDE 'org.openx.data.jsonserde.JsonSerDe'
WITH SERDEPROPERTIES (
  'ignore.malformed.json'     = 'true',
  'case.insensitive'          = 'true',
  'mapping.ingestion_date'    = '_ingestion_date',
  'mapping.country_searched'  = '_country_searched',
  'mapping.query_key'         = '_query_key',
  'mapping.query_string_used' = '_query_string_used',
  'mapping.run_id'            = '_run_id'
)
LOCATION 's3://dldw-s3-team-amg/raw/adzuna/daily_jobs/'
TBLPROPERTIES (
  'projection.enabled'        = 'true',
  'projection.dt.type'        = 'date',
  'projection.dt.format'      = 'yyyy-MM-dd',
  'projection.dt.range'       = '2025-01-01,NOW',
  'projection.dt.interval'    = '1',
  'projection.dt.interval.unit' = 'DAYS',
  'storage.location.template' = 's3://dldw-s3-team-amg/raw/adzuna/daily_jobs/dt=${dt}/'
);

-- ===== STEP 3: Setup 02_seed_technology =====
-- The curated technology list (seeds/dim_technology.csv), uploaded by deploy.sh
-- to s3://dldw-s3-team-amg/gold_seeds/dim_technology/. Edit the CSV and re-upload to change it.
CREATE EXTERNAL TABLE IF NOT EXISTS gold.seed_technology (
  technology_id string,
  technology    string,
  tech_group    string,
  terms_en      string,
  terms_de      string,
  github_area   string
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES ('separatorChar' = ',', 'quoteChar' = '"')
LOCATION 's3://dldw-s3-team-amg/gold_seeds/dim_technology/'
TBLPROPERTIES ('skip.header.line.count' = '1');

-- ===== STEP 4: Setup 03_raw_adzuna_backfill =====
-- Read-only table over the one-off 30-day backfill (adzuna-30d-backfill Lambda).
-- Same row format as daily jobs, partitioned by the posting's created date.
CREATE EXTERNAL TABLE IF NOT EXISTS gold.raw_adzuna_backfill (
  ingestion_date    string,
  country_searched  string,
  query_key         string,
  query_string_used string,
  run_id            string,
  adzuna_raw_job struct<
    id:string, title:string, description:string, created:string,
    salary_min:double, salary_max:double, salary_is_predicted:string,
    contract_time:string, contract_type:string,
    location:struct<display_name:string, area:array<string>>,
    company:struct<display_name:string>,
    category:struct<tag:string, label:string>
  >
)
PARTITIONED BY (created_dt string)
ROW FORMAT SERDE 'org.openx.data.jsonserde.JsonSerDe'
WITH SERDEPROPERTIES (
  'ignore.malformed.json'     = 'true',
  'case.insensitive'          = 'true',
  'mapping.ingestion_date'    = '_ingestion_date',
  'mapping.country_searched'  = '_country_searched',
  'mapping.query_key'         = '_query_key',
  'mapping.query_string_used' = '_query_string_used',
  'mapping.run_id'            = '_run_id'
)
LOCATION 's3://dldw-s3-team-amg/raw/adzuna_backfill/'
TBLPROPERTIES (
  'projection.enabled'             = 'true',
  'projection.created_dt.type'     = 'date',
  'projection.created_dt.format'   = 'yyyy-MM-dd',
  'projection.created_dt.range'    = '2025-01-01,NOW',
  'projection.created_dt.interval' = '1',
  'projection.created_dt.interval.unit' = 'DAYS',
  'storage.location.template'      = 's3://dldw-s3-team-amg/raw/adzuna_backfill/created_dt=${created_dt}/'
);

-- ===== STEP 5: Drop dim_technology =====
DROP TABLE IF EXISTS gold.dim_technology;

-- ===== STEP 6: Build dim_technology =====
CREATE TABLE gold.dim_technology WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/dim_technology/', format = 'PARQUET')
AS
-- gold.dim_technology : one row per AI technology (about 60), in 4 groups.
SELECT
  CAST(technology_id AS integer) AS technology_id,
  trim(technology)               AS technology,
  trim(tech_group)               AS tech_group,
  NULLIF(trim(github_area), '')  AS github_area   -- canonical GitHub topic of the ingestion (NULL = not trackable on GitHub)
FROM gold.seed_technology
WHERE technology_id IS NOT NULL AND technology_id <> '';

-- ===== STEP 7: Drop dim_technology_term =====
DROP TABLE IF EXISTS gold.dim_technology_term;

-- ===== STEP 8: Build dim_technology_term =====
CREATE TABLE gold.dim_technology_term WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/dim_technology_term/', format = 'PARQUET')
AS
-- gold.dim_technology_term : every English / German posting search term per technology.
-- term_norm is lower-cased, punctuation turned into spaces and padded with spaces,
-- so matching is whole-word: ' rag ' does not match 'storage'.
WITH t AS (
  SELECT CAST(technology_id AS integer) AS technology_id, terms_en, terms_de
  FROM gold.seed_technology
  WHERE technology_id IS NOT NULL AND technology_id <> ''
),
terms AS (
  SELECT technology_id, 'en' AS term_type, trim(x) AS term FROM t CROSS JOIN UNNEST(split(terms_en, '|')) AS u(x)
  UNION ALL
  SELECT technology_id, 'de', trim(x) FROM t CROSS JOIN UNNEST(split(terms_de, '|')) AS u(x)
)
SELECT DISTINCT
  technology_id,
  term_type,
  lower(term) AS term,
  ' ' || trim(regexp_replace(lower(term), '[^a-z0-9äöüß+#]+', ' ')) || ' ' AS term_norm
FROM terms
WHERE term <> '';

-- ===== STEP 9: Drop dim_country =====
DROP TABLE IF EXISTS gold.dim_country;

-- ===== STEP 10: Build dim_country =====
CREATE TABLE gold.dim_country WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/dim_country/', format = 'PARQUET')
AS
-- gold.dim_country : DACH countries (postings and OECD); GitHub has no country.
SELECT
  CAST(country_code AS varchar) AS country_code,
  CAST(country_name AS varchar) AS country_name,
  CAST(iso3 AS varchar)         AS iso3,
  CAST(currency AS varchar)     AS currency
FROM (
  VALUES ('de', 'Germany', 'DEU', 'EUR'),
         ('at', 'Austria', 'AUT', 'EUR'),
         ('ch', 'Switzerland', 'CHE', 'CHF')
) AS c (country_code, country_name, iso3, currency);

-- ===== STEP 11: Drop stg_adzuna_postings =====
DROP TABLE IF EXISTS gold.stg_adzuna_postings;

-- ===== STEP 12: Build stg_adzuna_postings =====
CREATE TABLE gold.stg_adzuna_postings WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/stg_adzuna_postings/', format = 'PARQUET')
AS
-- gold.stg_adzuna_postings : cleaned postings (curated zone), one row per posting.
-- Sources: daily ingestion + the one-off 30-day backfill (deduplicated together).
-- * de-duplicates the same job found by several queries or on several days (by id),
--   then the same job re-posted with a new id (hash of title, company, location)
-- * seniority from title rules (DE + EN); 'not stated' when no rule fires
-- * pay: only advertised pay (salary_is_predicted = 0), converted to a yearly midpoint
WITH src AS (
  SELECT
    adzuna_raw_job.id                          AS job_id,
    lower(country_searched)                    AS country_code,
    query_key,
    adzuna_raw_job.title                       AS title,
    adzuna_raw_job.description                 AS description,
    adzuna_raw_job.company.display_name        AS company,
    adzuna_raw_job.location.display_name       AS location,
    element_at(adzuna_raw_job.location.area, 2) AS region,       -- area[1] = country, [2] = state / canton
    adzuna_raw_job.category.tag                AS category_tag,
    adzuna_raw_job.contract_time               AS contract_time,
    adzuna_raw_job.salary_min                  AS salary_min,
    adzuna_raw_job.salary_max                  AS salary_max,
    COALESCE(adzuna_raw_job.salary_is_predicted, '1') AS salary_is_predicted,
    CAST(from_iso8601_timestamp(adzuna_raw_job.created) AS timestamp(6)) AS created_at,
    CAST(dt AS date)                           AS ingest_date,
    'daily'                                    AS source
  FROM gold.raw_adzuna_jobs
  WHERE adzuna_raw_job.id IS NOT NULL
  UNION ALL
  SELECT
    adzuna_raw_job.id                          AS job_id,
    lower(country_searched)                    AS country_code,
    query_key,
    adzuna_raw_job.title                       AS title,
    adzuna_raw_job.description                 AS description,
    adzuna_raw_job.company.display_name        AS company,
    adzuna_raw_job.location.display_name       AS location,
    element_at(adzuna_raw_job.location.area, 2) AS region,       -- area[1] = country, [2] = state / canton
    adzuna_raw_job.category.tag                AS category_tag,
    adzuna_raw_job.contract_time               AS contract_time,
    adzuna_raw_job.salary_min                  AS salary_min,
    adzuna_raw_job.salary_max                  AS salary_max,
    COALESCE(adzuna_raw_job.salary_is_predicted, '1') AS salary_is_predicted,
    CAST(from_iso8601_timestamp(adzuna_raw_job.created) AS timestamp(6)) AS created_at,
    CAST(created_dt AS date)                   AS ingest_date,
    'backfill_30d'                             AS source
  FROM gold.raw_adzuna_backfill
  WHERE adzuna_raw_job.id IS NOT NULL
),
queries AS (
  SELECT job_id, array_join(array_sort(array_agg(DISTINCT query_key)), ',') AS query_keys,
         MIN(ingest_date) AS first_seen_date, MAX(ingest_date) AS last_seen_date
  FROM src GROUP BY job_id
),
by_id AS (
  SELECT s.*, row_number() OVER (PARTITION BY job_id ORDER BY ingest_date DESC, query_key) AS rn
  FROM src s
),
one_per_id AS (
  SELECT b.*, q.query_keys, q.first_seen_date, q.last_seen_date,
    to_hex(md5(to_utf8(lower(COALESCE(title, '')) || '|' || lower(COALESCE(company, '')) || '|' || lower(COALESCE(location, ''))))) AS posting_hash
  FROM by_id b JOIN queries q ON q.job_id = b.job_id
  WHERE b.rn = 1
),
by_hash AS (
  SELECT *, row_number() OVER (PARTITION BY posting_hash ORDER BY created_at, job_id) AS rn_hash
  FROM one_per_id
),
clean AS (
  SELECT
    *,
    COALESCE(CAST(created_at AS date), first_seen_date) AS posting_date,
    salary_is_predicted IN ('0', 'false') AND salary_min IS NOT NULL AND salary_min > 0 AS has_advertised_pay,
    (COALESCE(salary_min, 0) + COALESCE(salary_max, salary_min, 0)) / 2.0 AS pay_mid_raw
  FROM by_hash
  WHERE rn_hash = 1
)
SELECT
  job_id,
  posting_hash,
  country_code,
  region,
  location,
  company,
  title,
  description,
  category_tag,
  contract_time,
  query_keys,
  posting_date,
  first_seen_date,
  last_seen_date,
  CASE
    WHEN regexp_like(lower(title), '(^|[^a-z])(junior|jr|entry|graduate|absolvent|absolventin|berufseinsteiger|einsteiger|trainee|werkstudent|werkstudentin|praktikum|praktikant|praktikantin|intern|internship|ausbildung)([^a-z]|$)') THEN 'junior'
    WHEN regexp_like(lower(title), '(^|[^a-z])(senior|sr|lead|principal|staff|head|architect|architekt|architektin|expert|experte|expertin|leiter|leiterin|teamlead)([^a-z]|$)') THEN 'senior'
    WHEN regexp_like(lower(title), '(^|[^a-z])(mid|mid-level|intermediate|professional|regular)([^a-z]|$)') THEN 'mid'
    ELSE 'not stated'
  END AS seniority,
  has_advertised_pay,
  CASE WHEN has_advertised_pay THEN
    CASE
      WHEN pay_mid_raw < 200    THEN pay_mid_raw * 2080   -- hourly  -> yearly (40h x 52w)
      WHEN pay_mid_raw < 20000  THEN pay_mid_raw * 12     -- monthly -> yearly
      ELSE pay_mid_raw                                    -- already yearly
    END
  END AS pay_yearly_mid,
  CASE WHEN country_code = 'ch' THEN 'CHF' ELSE 'EUR' END AS pay_currency,
  CAST(current_timestamp AS timestamp(6)) AS refreshed_at
FROM clean;

-- ===== STEP 13: Drop posting_technology =====
DROP TABLE IF EXISTS gold.posting_technology;

-- ===== STEP 14: Build posting_technology =====
CREATE TABLE gold.posting_technology WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/posting_technology/', format = 'PARQUET')
AS
-- gold.posting_technology : which technologies each posting names (title + description).
-- matched_term is kept for the 100-posting audit. Descriptions are shortened by Adzuna,
-- so counts are lower bounds.
WITH p AS (
  SELECT job_id,
         ' ' || trim(regexp_replace(lower(COALESCE(title, '') || ' ' || COALESCE(description, '')), '[^a-z0-9äöüß+#]+', ' ')) || ' ' AS txt
  FROM gold.stg_adzuna_postings
),
t AS (
  SELECT technology_id, term, term_norm
  FROM gold.dim_technology_term
  WHERE term_type IN ('en', 'de')
)
SELECT p.job_id, t.technology_id, min(t.term) AS matched_term
FROM p CROSS JOIN t
WHERE strpos(p.txt, t.term_norm) > 0
GROUP BY p.job_id, t.technology_id;

-- ===== STEP 15: Drop fact_github_activity_week =====
DROP TABLE IF EXISTS gold.fact_github_activity_week;

-- ===== STEP 16: Build fact_github_activity_week =====
CREATE TABLE gold.fact_github_activity_week WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/fact_github_activity_week/', format = 'PARQUET')
AS
-- gold.fact_github_activity_week : supply side per week and GitHub area (global; GitHub has no country).
-- github-daily-ingestion tracks the top repos for 19 canonical topics (llm, rag, mcp, ...);
-- silver daily_repo_activity.topic and repositories.discovered_topics hold those topics.
-- dim_technology.github_area links each AI technology to one of them, so BQ3 compares at area level.
WITH areas AS (
  SELECT DISTINCT github_area FROM gold.dim_technology WHERE github_area IS NOT NULL
),
repo_area AS (
  SELECT DISTINCT repository_id, lower(trim(topic)) AS github_area
  FROM github_silver.daily_repo_activity WHERE topic IS NOT NULL
  UNION
  SELECT DISTINCT r.repository_id, lower(trim(x))
  FROM github_silver.repositories r CROSS JOIN UNNEST(r.discovered_topics) AS u(x)
),
repo_area_ai AS (
  SELECT ra.* FROM repo_area ra JOIN areas a ON a.github_area = ra.github_area
),
repo_day AS (       -- MAX removes rows loaded twice and rows repeated once per topic
  SELECT activity_date, repository_id,
         MAX(COALESCE(commit_count, 0)) AS commits,
         MAX(stargazers_count)          AS stars
  FROM github_silver.daily_repo_activity
  WHERE activity_date IS NOT NULL
  GROUP BY 1, 2
),
repo_week AS (
  SELECT CAST(date_trunc('week', activity_date) AS date) AS week_start, repository_id,
         SUM(commits) AS commits, MAX(stars) AS stars
  FROM repo_day GROUP BY 1, 2
),
repo_week_g AS (
  SELECT *, stars - LAG(stars) OVER (PARTITION BY repository_id ORDER BY week_start) AS stars_gained
  FROM repo_week
),
created AS (
  SELECT repository_id, CAST(date_trunc('week', MIN(created_at)) AS date) AS created_week
  FROM github_silver.repositories GROUP BY 1
),
new_repos AS (
  SELECT c.created_week AS week_start, ra.github_area, COUNT(DISTINCT c.repository_id) AS new_repos
  FROM created c JOIN repo_area_ai ra ON ra.repository_id = c.repository_id
  GROUP BY 1, 2
),
activity AS (
  SELECT w.week_start, ra.github_area,
         COUNT(DISTINCT w.repository_id)                                  AS tracked_repos,
         COUNT(DISTINCT CASE WHEN w.commits > 0 THEN w.repository_id END) AS active_repos,
         CAST(SUM(w.commits) AS bigint)                                   AS commits,
         CAST(SUM(GREATEST(COALESCE(w.stars_gained, 0), 0)) AS bigint)    AS stars_gained
  FROM repo_week_g w JOIN repo_area_ai ra ON ra.repository_id = w.repository_id
  GROUP BY 1, 2
)
SELECT
  COALESCE(a.week_start, n.week_start)   AS week_start,
  COALESCE(a.github_area, n.github_area) AS github_area,
  COALESCE(a.tracked_repos, 0)           AS tracked_repos,
  COALESCE(a.active_repos, 0)            AS active_repos,
  COALESCE(a.commits, 0)                 AS commits,
  COALESCE(a.stars_gained, 0)            AS stars_gained,   -- only moves on days discovery refreshes star counts
  COALESCE(n.new_repos, 0)               AS new_repos,      -- tracked repos by creation week (top repos only)
  CAST(current_timestamp AS timestamp(6))   AS refreshed_at
FROM activity a
FULL OUTER JOIN new_repos n ON n.week_start = a.week_start AND n.github_area = a.github_area;

-- ===== STEP 17: Drop fact_ai_demand_day =====
DROP TABLE IF EXISTS gold.fact_ai_demand_day;

-- ===== STEP 18: Build fact_ai_demand_day =====
CREATE TABLE gold.fact_ai_demand_day WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/fact_ai_demand_day/', format = 'PARQUET')
AS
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
  CAST(current_timestamp AS timestamp(6))                                 AS refreshed_at
FROM gold.stg_adzuna_postings p
JOIN gold.posting_technology pt ON pt.job_id = p.job_id
GROUP BY 1, 2, 3, 4, 5;

-- ===== STEP 19: Drop fact_it_demand_day =====
DROP TABLE IF EXISTS gold.fact_it_demand_day;

-- ===== STEP 20: Build fact_it_demand_day =====
CREATE TABLE gold.fact_it_demand_day WITH (table_type = 'ICEBERG', is_external = false, location = 's3://dldw-s3-team-amg/gold_iceberg/fact_it_demand_day/', format = 'PARQUET')
AS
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
  CAST(current_timestamp AS timestamp(6))                                  AS refreshed_at
FROM gold.stg_adzuna_postings p
LEFT JOIN ai ON ai.job_id = p.job_id
GROUP BY 1, 2, 3, 4;

-- ===== STEP 21: View 01_v_bq1_tech_share_weekly =====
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
LEFT JOIN gold.dim_country c ON c.country_code = a.country_code;

-- ===== STEP 22: View 02_v_bq1_growth_8w =====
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
GROUP BY 1, 2, 3, 4;

-- ===== STEP 23: View 03_v_bq2_seniority_pay_weekly =====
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
  approx_percentile(CASE WHEN is_ai AND has_advertised_pay THEN pay_yearly_mid END, 0.5)     AS median_pay_ai,
  approx_percentile(CASE WHEN NOT is_ai AND has_advertised_pay THEN pay_yearly_mid END, 0.5) AS median_pay_non_ai,
  max(pay_currency)                                                AS pay_currency
FROM p
GROUP BY 1, 2, 3;

-- ===== STEP 24: View 04_v_bq3_activity_vs_demand =====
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
LEFT JOIN dm ON dm.github_area = a.github_area;

-- ===== STEP 25: View 05_v_dq_sources_daily =====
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
GROUP BY 1, 2;

-- ===== STEP 26: View 06_v_dq_classifier_sample =====
-- Classifier audit (proposal: precision on 100 hand-labelled postings).
-- Export this view to CSV, label 'correct' yes/no by hand, and compute precision per term.
CREATE OR REPLACE VIEW gold.v_dq_classifier_sample AS
SELECT pt.job_id, t.technology, pt.matched_term, p.seniority, p.title,
       substr(p.description, 1, 300) AS description_start
FROM gold.posting_technology pt
JOIN gold.stg_adzuna_postings p ON p.job_id = pt.job_id
JOIN gold.dim_technology t ON t.technology_id = pt.technology_id
ORDER BY xxhash64(to_utf8(pt.job_id || CAST(pt.technology_id AS varchar)))
LIMIT 100;

-- ===== STEP 27: View 07_v_bq3_github_trend_weekly =====
-- BQ3 long view: weekly GitHub activity per area since 2019 (from the historical backfill).
CREATE OR REPLACE VIEW gold.v_bq3_github_trend_weekly AS
SELECT
  week_start, github_area, active_repos, commits, new_repos,
  CAST(commits AS double) / NULLIF(SUM(commits) OVER (PARTITION BY week_start), 0) AS commit_share
FROM gold.fact_github_activity_week
WHERE week_start < CAST(date_trunc('week', current_date) AS date);
