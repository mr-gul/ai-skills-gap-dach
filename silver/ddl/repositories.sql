CREATE EXTERNAL TABLE `github_silver.repositories`(
  `repository_id` bigint, 
  `full_name` string, 
  `html_url` string, 
  `description` string, 
  `language` string, 
  `created_at` timestamp, 
  `stargazers_count` int, 
  `forks_count` int, 
  `open_issues_count` int, 
  `discovered_topics` array<string>, 
  `first_discovered_at` timestamp, 
  `last_discovered_at` timestamp, 
  `run_id` string)
PARTITIONED BY ( 
  `dt` string)
ROW FORMAT SERDE 
  'org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe' 
STORED AS INPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat' 
OUTPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat'
LOCATION
  's3://dldw-s3-team-amg/silver/repositories/'
TBLPROPERTIES (
  'auto.purge'='false', 
  'has_encrypted_data'='false', 
  'numFiles'='-1', 
  'parquet.compression'='SNAPPY', 
  'totalSize'='-1', 
  'transactional'='false', 
  'trino_query_id'='20261121_102830_00079_swp7a', 
  'trino_version'='0.215-24708-g8f63ec7')
;
