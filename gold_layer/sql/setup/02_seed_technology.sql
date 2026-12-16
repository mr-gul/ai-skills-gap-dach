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
TBLPROPERTIES ('skip.header.line.count' = '1')
