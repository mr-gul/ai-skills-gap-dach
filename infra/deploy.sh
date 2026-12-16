#!/usr/bin/env bash
# Deploys the whole pipeline into an AWS account with CloudFormation.
#
#   export BUCKET=<new-globally-unique-bucket-name>
#   export GITHUB_TOKEN=... ADZUNA_APP_ID=... ADZUNA_APP_KEY=...   # or you are prompted
#   bash infra/deploy.sh
#
# Optional: REGION (us-east-1), STACK (ai-skills-gap-dach), ROLE_ARN (default: LabRole of the account),
#           ENABLE_BACKFILL (false).
# Needs: AWS CLI v2, zip, credentials for the target account.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

: "${BUCKET:?Set BUCKET to a new, globally unique S3 bucket name}"
REGION="${REGION:-us-east-1}"
STACK="${STACK:-ai-skills-gap-dach}"
ENABLE_BACKFILL="${ENABLE_BACKFILL:-false}"
export AWS_DEFAULT_REGION="$REGION"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
ROLE_ARN="${ROLE_ARN:-arn:aws:iam::${ACCOUNT}:role/LabRole}"
[ -n "${GITHUB_TOKEN:-}" ]   || { read -rsp "GitHub token: " GITHUB_TOKEN; echo; }
[ -n "${ADZUNA_APP_ID:-}" ]  || { read -rsp "Adzuna app id: " ADZUNA_APP_ID; echo; }
[ -n "${ADZUNA_APP_KEY:-}" ] || { read -rsp "Adzuna app key: " ADZUNA_APP_KEY; echo; }
echo "Account $ACCOUNT, region $REGION, bucket $BUCKET, role $ROLE_ARN"

# The SQL and the state machine were written for the original bucket; point them at this one.
ORIG_BUCKET="dldw-s3-team-amg"
swap_bucket () { sed -i "s#${ORIG_BUCKET}#${BUCKET}#g" "$@"; }

# 1) Data lake bucket ----------------------------------------------------------------
if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  if [ "$REGION" = "us-east-1" ]; then
    aws s3api create-bucket --bucket "$BUCKET" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET" \
      --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null
  fi
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  echo "Created bucket $BUCKET"
fi

# 2) Build code packages ---------------------------------------------------------------
rm -rf build && mkdir -p build
for d in github_daily adzuna_daily adzuna_historical adzuna_30d_backfill; do
  mkdir -p "build/$d" && cp ingestion/$d/*.py "build/$d/"
done
mkdir -p build/gold_refresh
cp gold_layer/lambda/gold_refresh.py build/gold_refresh/
cp -r gold_layer/sql build/gold_refresh/sql
swap_bucket build/gold_refresh/sql/*/*.sql
cp orchestration/TechTracker-Daily-ELT.asl.json build/
swap_bucket build/TechTracker-Daily-ELT.asl.json
mkdir -p build/silver_ddl && cp silver/ddl/*.sql build/silver_ddl/
swap_bucket build/silver_ddl/*.sql

# 3) Package and deploy the stack ---------------------------------------------------------
aws cloudformation package \
  --template-file infra/template.yaml \
  --s3-bucket "$BUCKET" --s3-prefix deploy \
  --output-template-file build/packaged.yaml >/dev/null

aws cloudformation deploy \
  --template-file build/packaged.yaml \
  --stack-name "$STACK" \
  --parameter-overrides \
    DataBucket="$BUCKET" \
    ExecutionRoleArn="$ROLE_ARN" \
    GitHubToken="$GITHUB_TOKEN" \
    AdzunaAppId="$ADZUNA_APP_ID" \
    AdzunaAppKey="$ADZUNA_APP_KEY" \
    EnableAdzunaBackfill="$ENABLE_BACKFILL" \
  --no-fail-on-empty-changeset

# 4) Technology seed read by gold.seed_technology ------------------------------------------
aws s3 cp gold_layer/seeds/dim_technology.csv \
  "s3://$BUCKET/gold_seeds/dim_technology/dim_technology.csv" --only-show-errors

# 5) Silver tables and views (the ELT inserts into them, so they must exist first) ---------
athena () {  # run one statement, wait, fail loudly unless the object already exists
  local qid state reason
  qid=$(aws athena start-query-execution --query-string "$1" \
        --query-execution-context Database=github_silver \
        --result-configuration "OutputLocation=s3://$BUCKET/athena-results/" \
        --query QueryExecutionId --output text)
  while :; do
    state=$(aws athena get-query-execution --query-execution-id "$qid" \
            --query QueryExecution.Status.State --output text)
    case "$state" in SUCCEEDED) return 0 ;; FAILED|CANCELLED) break ;; esac
    sleep 2
  done
  reason=$(aws athena get-query-execution --query-execution-id "$qid" \
           --query QueryExecution.Status.StateChangeReason --output text)
  if [[ "$reason" == *"already exists"* ]]; then echo "   (exists)"; return 0; fi
  echo "   Athena $state: $reason" >&2; return 1
}
for f in build/silver_ddl/*.sql; do      # external tables first, views after
  grep -q '^CREATE EXTERNAL TABLE' "$f" || continue
  echo "Silver table $(basename "$f" .sql)"; athena "$(sed 's/;[[:space:]]*$//' "$f")"
done
for f in build/silver_ddl/*.sql; do
  grep -q '^CREATE VIEW' "$f" || continue
  echo "Silver view $(basename "$f" .sql)"; athena "$(sed 's/;[[:space:]]*$//' "$f")"
done

cat <<EOF

Deployed stack $STACK. The schedules now run every day on their own.
To fill the lake right away instead of waiting for the schedules:
  aws lambda invoke --function-name github-daily-ingestion --cli-read-timeout 900 out.json
  aws lambda invoke --function-name adzuna-daily-ingestion --cli-read-timeout 900 out.json
  aws stepfunctions start-execution --state-machine-arn \\
    \$(aws cloudformation describe-stacks --stack-name $STACK \\
       --query "Stacks[0].Outputs[?OutputKey=='StateMachineArn'].OutputValue" --output text)
When the ELT succeeds, gold-refresh builds the gold layer.
EOF
