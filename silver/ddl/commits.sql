CREATE EXTERNAL TABLE `github_silver.commits`(
  `repository_id` bigint, 
  `sha` string, 
  `author_name` string, 
  `author_login` string, 
  `author_date` timestamp, 
  `committer_name` string, 
  `committer_login` string, 
  `committer_date` timestamp, 
  `message` string, 
  `comment_count` int, 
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
  's3://dldw-s3-team-amg/silver/commits/'
TBLPROPERTIES (
  'auto.purge'='false', 
  'has_encrypted_data'='false', 
  'numFiles'='-1', 
  'parquet.compression'='SNAPPY', 
  'totalSize'='-1', 
  'transactional'='false', 
  'trino_query_id'='20261121_103624_00096_u28zi', 
  'trino_version'='0.215-24708-g8f63ec7')
;
