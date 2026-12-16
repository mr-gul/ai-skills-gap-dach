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
)
