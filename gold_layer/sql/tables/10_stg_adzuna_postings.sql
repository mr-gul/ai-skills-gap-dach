-- gold.stg_adzuna_postings : cleaned postings (curated zone), one row per posting.
-- Sources: daily ingestion + the one-off 30-day backfill (deduplicated together).
-- * de-duplicates the same job found by several queries or on several days (by id),
--   then the same job re-posted with a new id (hash of title, company, location)
-- * seniority from title rules (DE + EN); 'not stated' when no rule fires
-- * pay: only advertised pay (salary_is_predicted = 0), converted to a yearly midpoint
--   (2026-12-13 fix) midpoint < 200 = hourly x 2080; 200-999 = day rate or placeholder -> no pay;
--   1,000-9,999 = monthly x 12; >= 10,000 = yearly (so yearly apprentice pay < 20k is no longer x 12).
--   pay_yearly_mid is NULL outside 20k-250k or when salary_max > 3 x salary_min.
--   pay_comparable = usable pay AND not intern / Werkstudent / Ausbildung / trainee / Minijob / part-time.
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
    CAST(from_iso8601_timestamp(adzuna_raw_job.created) AS timestamp) AS created_at,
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
    CAST(from_iso8601_timestamp(adzuna_raw_job.created) AS timestamp) AS created_at,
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
),
converted AS (
  SELECT
    *,
    CASE WHEN has_advertised_pay THEN
      CASE
        WHEN pay_mid_raw < 200    THEN pay_mid_raw * 2080   -- hourly  -> yearly (40h x 52w)
        WHEN pay_mid_raw < 1000   THEN NULL                 -- day rate or placeholder: unit unknown
        WHEN pay_mid_raw < 10000  THEN pay_mid_raw * 12     -- monthly -> yearly
        ELSE pay_mid_raw                                    -- already yearly
      END
    END AS pay_yearly_converted,
    (  regexp_like(lower(title), 'werkstudent|working student|praktikum|praktikant|ausbildung|azubi|duales studium|dualer student|trainee|minijob|aushilfe|part[- ]time')
    OR regexp_like(lower(title), '(^|[^a-z])(intern|interns|internship)([^a-z]|$)')
    OR (regexp_like(lower(title), 'teilzeit') AND NOT regexp_like(lower(title), 'vollzeit'))
    OR COALESCE(contract_time, '') = 'part_time'
    ) AS is_trainee_or_parttime
  FROM clean
),
checked AS (
  SELECT
    *,
    CASE WHEN pay_yearly_converted BETWEEN 20000 AND 250000
          AND (salary_max IS NULL OR salary_max <= 3 * salary_min)
         THEN pay_yearly_converted END AS pay_yearly_checked
  FROM converted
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
  salary_min,
  salary_max,
  pay_yearly_checked AS pay_yearly_mid,
  is_trainee_or_parttime,
  pay_yearly_checked IS NOT NULL AND NOT is_trainee_or_parttime AS pay_comparable,
  CASE WHEN country_code = 'ch' THEN 'CHF' ELSE 'EUR' END AS pay_currency,
  CAST(current_timestamp AS timestamp) AS refreshed_at
FROM checked
