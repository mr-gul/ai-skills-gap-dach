CREATE EXTERNAL TABLE `github_silver.silver_adzuna_jobs`(
  `year_week` date, 
  `topic` varchar(12), 
  `job_id` string, 
  `job_title` string)
ROW FORMAT SERDE 
  'org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe' 
STORED AS INPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat' 
OUTPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat'
LOCATION
  's3://dldw-s3-team-amg/silver/adzuna_jobs/'
TBLPROPERTIES (
  'auto.purge'='false', 
  'has_encrypted_data'='false', 
  'numFiles'='-1', 
  'parquet.compression'='SNAPPY', 
  'totalSize'='-1', 
  'transactional'='false', 
  'trino_query_id'='20261126_180100_00061_78j5u', 
  'trino_version'='0.215-24710-g569a4b0')
;
