CREATE EXTERNAL TABLE `github_silver.daily_repo_activity`(
  `activity_date` date, 
  `repository_id` bigint, 
  `full_name` string, 
  `topic` string, 
  `stargazers_count` int, 
  `commit_count` int, 
  `run_id` string, 
  `dt` string)
PARTITIONED BY ( 
  `activity_year` bigint)
ROW FORMAT SERDE 
  'org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe' 
STORED AS INPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat' 
OUTPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat'
LOCATION
  's3://dldw-s3-team-amg/silver/daily_repo_activity/'
TBLPROPERTIES (
  'auto.purge'='false', 
  'has_encrypted_data'='false', 
  'numFiles'='-1', 
  'parquet.compression'='SNAPPY', 
  'totalSize'='-1', 
  'transactional'='false', 
  'trino_query_id'='20261121_104031_00196_xwf3r', 
  'trino_version'='0.215-24708-g8f63ec7')
;
