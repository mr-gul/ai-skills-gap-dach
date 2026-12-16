#!/usr/bin/env bash
# Deploys the one-off Adzuna 30-day backfill. Run from gold_layer/:  bash infra/deploy_backfill.sh
# Creates only: Lambda adzuna-30d-backfill + schedule adzuna-30d-backfill-every-3h.
# Reuses the daily Lambda's role and API keys (keys are copied, never printed).
set -euo pipefail
export AWS_DEFAULT_REGION=us-east-1
FN=adzuna-30d-backfill
SCHED=adzuna-30d-backfill-every-3h

ROLE=$(aws lambda get-function-configuration --function-name adzuna-daily-ingestion --query Role --output text)
KEYS=$(aws lambda get-function-configuration --function-name adzuna-daily-ingestion \
  --query 'Environment.Variables.{ADZUNA_APP_ID:ADZUNA_APP_ID,ADZUNA_APP_KEY:ADZUNA_APP_KEY}' --output json)

BUILD=$(mktemp -d)
cp ../ingestion/adzuna_30d_backfill/adzuna_30d_backfill.py "$BUILD/"
(cd "$BUILD" && zip -q fn.zip adzuna_30d_backfill.py)

aws lambda create-function --function-name "$FN" --runtime python3.12 \
  --handler adzuna_30d_backfill.lambda_handler --role "$ROLE" --timeout 900 --memory-size 256 \
  --environment "{\"Variables\": $KEYS}" --zip-file "fileb://$BUILD/fn.zip" >/dev/null
aws lambda wait function-active-v2 --function-name "$FN"
FN_ARN=$(aws lambda get-function --function-name "$FN" --query Configuration.FunctionArn --output text)

SCHED_ROLE=$(aws scheduler get-schedule --name adzuna-daily-ingestion-schedule --query Target.RoleArn --output text)
aws scheduler create-schedule --name "$SCHED" --schedule-expression 'rate(3 hours)' \
  --flexible-time-window Mode=OFF --target "Arn=$FN_ARN,RoleArn=$SCHED_ROLE" >/dev/null
echo "Deployed $FN with schedule $SCHED (every 3 hours)."
