#!/usr/bin/env bash
# Deploys the gold layer. Run from the gold_layer/ folder:  bash infra/deploy.sh
# Only CREATES new resources: Lambda gold-refresh,
# EventBridge rule gold-refresh-after-silver, Glue database gold, s3://.../gold/.
# It does NOT modify the existing Lambdas, Step Function, Glue jobs or silver tables.
#
set -euo pipefail

REGION=us-east-1
BUCKET=dldw-s3-team-amg
FN=gold-refresh
ROLE_NAME=gold-refresh-role
RULE=gold-refresh-after-silver
SFN_NAME=TechTracker-Daily-ELT
export AWS_DEFAULT_REGION=$REGION

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
SFN_ARN=$(aws stepfunctions list-state-machines \
  --query "stateMachines[?name=='$SFN_NAME'].stateMachineArn | [0]" --output text)
echo "Account $ACCOUNT, state machine $SFN_ARN"

# 1) IAM role: reuse an existing one (this account cannot create roles).
#    Default = the role your github-daily-ingestion Lambda already uses (on AWS Academy that is LabRole).
#    Override with:  export ROLE_ARN=arn:aws:iam::<acct>:role/LabRole
if [[ -z "${ROLE_ARN:-}" ]]; then
  ROLE_ARN=$(aws lambda get-function-configuration --function-name github-daily-ingestion \
    --query Role --output text)
fi
echo "Using role $ROLE_ARN"

# 2) Upload the technology list (read by the external table gold.seed_technology)
aws s3 cp seeds/dim_technology.csv "s3://$BUCKET/gold_seeds/dim_technology/dim_technology.csv"

# 3) Package Lambda (handler + SQL files)
BUILD=$(mktemp -d)
cp lambda/gold_refresh.py "$BUILD/"
mkdir -p "$BUILD/sql" && cp -r sql/setup sql/tables sql/views "$BUILD/sql/"
(cd "$BUILD" && zip -qr function.zip .)

if aws lambda get-function --function-name "$FN" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$FN" --zip-file "fileb://$BUILD/function.zip" >/dev/null
else
  aws lambda create-function --function-name "$FN" \
    --runtime python3.12 --handler gold_refresh.handler \
    --role "$ROLE_ARN" --timeout 900 --memory-size 256 \
    --environment "Variables={BUCKET=$BUCKET,GOLD_DB=gold,WORKGROUP=primary}" \
    --zip-file "fileb://$BUILD/function.zip" >/dev/null
fi
aws lambda wait function-active-v2 --function-name "$FN" || true
aws lambda wait function-updated-v2 --function-name "$FN" || true
FN_ARN=$(aws lambda get-function --function-name "$FN" --query Configuration.FunctionArn --output text)
echo "Lambda ready: $FN_ARN"

# 4) EventBridge: run gold refresh after every SUCCEEDED silver run
aws events put-rule --name "$RULE" --state ENABLED \
  --description "Refresh gold layer after $SFN_NAME succeeds" \
  --event-pattern "{\"source\":[\"aws.states\"],\"detail-type\":[\"Step Functions Execution Status Change\"],\"detail\":{\"status\":[\"SUCCEEDED\"],\"stateMachineArn\":[\"$SFN_ARN\"]}}" >/dev/null
aws lambda add-permission --function-name "$FN" --statement-id allow-eventbridge-gold \
  --action lambda:InvokeFunction --principal events.amazonaws.com \
  --source-arn "arn:aws:events:$REGION:$ACCOUNT:rule/$RULE" >/dev/null 2>&1 || true
aws events put-targets --rule "$RULE" --targets "Id=gold-refresh,Arn=$FN_ARN" >/dev/null
echo "Rule $RULE -> $FN created"

echo
echo "Done. Build gold once now with:"
echo "  aws lambda invoke --function-name $FN --cli-read-timeout 900 out.json && cat out.json"
