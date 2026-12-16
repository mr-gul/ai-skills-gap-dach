#!/usr/bin/env bash
# Removes everything deploy.sh created. Silver and ingestion are untouched.
set -uo pipefail
export AWS_DEFAULT_REGION=us-east-1
aws events remove-targets --rule gold-refresh-after-silver --ids gold-refresh
aws events delete-rule --name gold-refresh-after-silver
aws lambda delete-function --function-name gold-refresh
for t in $(aws glue get-tables --database-name gold --query 'TableList[].Name' --output text 2>/dev/null); do
  aws glue delete-table --database-name gold --name "$t"
done
aws glue delete-database --name gold
aws s3 rm s3://dldw-s3-team-amg/gold/ --recursive
aws s3 rm s3://dldw-s3-team-amg/gold_seeds/ --recursive
