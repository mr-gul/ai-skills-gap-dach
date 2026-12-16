CREATE EXTERNAL TABLE `github_silver.devgpt_prompts`(
  `col0` string, 
  `col1` string, 
  `col2` string, 
  `col3` string, 
  `col4` string, 
  `col5` string)
ROW FORMAT DELIMITED 
  FIELDS TERMINATED BY ',' 
STORED AS INPUTFORMAT 
  'org.apache.hadoop.mapred.TextInputFormat' 
OUTPUTFORMAT 
  'org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat'
LOCATION
  's3://dldw-s3-team-amg/silver/devgpt_prompts/'
TBLPROPERTIES (
  'CRAWL_RUN_ID'='7cd9cf71-5c5d-4f85-b710-1adfe8ac6200', 
  'CrawlerSchemaDeserializerVersion'='1.0', 
  'CrawlerSchemaSerializerVersion'='1.0', 
  'UPDATED_BY_CRAWLER'='devgpt_silver_crawler', 
  'areColumnsQuoted'='false', 
  'averageRecordSize'='507', 
  'classification'='csv', 
  'columnsOrdered'='true', 
  'compressionType'='none', 
  'delimiter'=',', 
  'objectCount'='1', 
  'recordCount'='133525', 
  'sizeKey'='67697210', 
  'typeOfData'='file')
;
