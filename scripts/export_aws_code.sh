#!/usr/bin/env bash
# Export the pipeline code and definitions that live only in AWS, so they can be versioned in git.
#
# Run it in AWS CloudShell (same account and region as the pipeline):
#   bash export_aws_code.sh            # writes aws_export.zip in the current folder
#
# What it exports (code and structure only, never secret values):
#   lambdas/<name>/          function code + config.json (runtime, handler, env var NAMES only)
#   glue_jobs/<name>/        job script from S3 + job.json (without DefaultArguments values)
#   glue_crawlers/           crawler definitions
#   athena_ddl/<db>/         SHOW CREATE TABLE / VIEW for every table in github_silver and gold
#   stepfunctions/           state machine definitions
#   schedules/               EventBridge rules + targets, and EventBridge Scheduler schedules
# At the end the AWS account ID is replaced with <acct> in every exported file.
set -euo pipefail

BUCKET="${BUCKET:-dldw-s3-team-amg}"
DATABASES="${DATABASES:-github_silver gold}"
ATHENA_OUT="s3://${BUCKET}/athena-results/export/"
OUT="aws_export"

rm -rf "$OUT" aws_export.zip
mkdir -p "$OUT"/{lambdas,glue_jobs,glue_crawlers,athena_ddl,stepfunctions,schedules}

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

echo "== Lambda functions"
for fn in $(aws lambda list-functions --query 'Functions[].FunctionName' --output text); do
  echo "   $fn"
  d="$OUT/lambdas/$fn"; mkdir -p "$d"
  url=$(aws lambda get-function --function-name "$fn" --query 'Code.Location' --output text)
  curl -sSL "$url" -o "/tmp/$fn.zip" && unzip -oq "/tmp/$fn.zip" -d "$d" && rm -f "/tmp/$fn.zip"
  aws lambda get-function-configuration --function-name "$fn" \
    --query '{Runtime:Runtime,Handler:Handler,Timeout:Timeout,MemorySize:MemorySize,Role:Role,EnvVarNames:keys(Environment.Variables || `{}`)}' \
    > "$d/config.json"
done

echo "== Glue jobs"
for job in $(aws glue list-jobs --query 'JobNames[]' --output text); do
  echo "   $job"
  d="$OUT/glue_jobs/$job"; mkdir -p "$d"
  aws glue get-job --job-name "$job" \
    --query 'Job.{Name:Name,Role:Role,Command:Command,GlueVersion:GlueVersion,WorkerType:WorkerType,NumberOfWorkers:NumberOfWorkers,ArgumentNames:keys(DefaultArguments || `{}`)}' \
    > "$d/job.json"
  script=$(aws glue get-job --job-name "$job" --query 'Job.Command.ScriptLocation' --output text)
  [ -n "$script" ] && [ "$script" != "None" ] && aws s3 cp "$script" "$d/" --only-show-errors || true
done

echo "== Glue crawlers"
aws glue get-crawlers --query 'Crawlers[].{Name:Name,Role:Role,DatabaseName:DatabaseName,Targets:Targets,Schedule:Schedule,SchemaChangePolicy:SchemaChangePolicy,TablePrefix:TablePrefix,Configuration:Configuration}' \
  > "$OUT/glue_crawlers/crawlers.json"

echo "== Athena DDL"
athena_ddl () {  # $1 = statement, $2 = output file
  local qid state
  qid=$(aws athena start-query-execution --query-string "$1" \
        --result-configuration "OutputLocation=${ATHENA_OUT}" \
        --query QueryExecutionId --output text)
  for _ in $(seq 1 60); do
    state=$(aws athena get-query-execution --query-execution-id "$qid" \
            --query QueryExecution.Status.State --output text)
    case "$state" in SUCCEEDED|FAILED|CANCELLED) break ;; esac
    sleep 1
  done
  if [ "$state" = "SUCCEEDED" ]; then
    aws athena get-query-results --query-execution-id "$qid" \
      --query 'ResultSet.Rows[].Data[0].VarCharValue' --output text | tr '\t' '\n' > "$2"
    echo ";" >> "$2"
  else
    echo "   (skipped: $1 -> $state)"
  fi
}
for db in $DATABASES; do
  mkdir -p "$OUT/athena_ddl/$db"
  aws glue get-tables --database-name "$db" --query 'TableList[].[Name,TableType]' --output text |
  while read -r name ttype; do
    echo "   $db.$name"
    if [ "$ttype" = "VIRTUAL_VIEW" ]; then
      athena_ddl "SHOW CREATE VIEW ${db}.${name}" "$OUT/athena_ddl/$db/${name}.sql"
    else
      athena_ddl "SHOW CREATE TABLE \`${db}\`.\`${name}\`" "$OUT/athena_ddl/$db/${name}.sql"
    fi
  done
done

echo "== Step Functions"
for arn in $(aws stepfunctions list-state-machines --query 'stateMachines[].stateMachineArn' --output text); do
  name="${arn##*:}"
  echo "   $name"
  aws stepfunctions describe-state-machine --state-machine-arn "$arn" \
    --query definition --output text > "$OUT/stepfunctions/${name}.json"
done

echo "== Schedules"
aws events list-rules > "$OUT/schedules/eventbridge_rules.json"
for rule in $(aws events list-rules --query 'Rules[].Name' --output text); do
  aws events list-targets-by-rule --rule "$rule" \
    --query 'Targets[].{Id:Id,Arn:Arn,RoleArn:RoleArn}' > "$OUT/schedules/targets_${rule}.json"
done
aws scheduler list-schedules > "$OUT/schedules/scheduler_schedules.json" 2>/dev/null || true

echo "== Removing the account ID"
grep -rl "$ACCOUNT" "$OUT" | xargs -r sed -i "s/${ACCOUNT}/<acct>/g"

zip -qr aws_export.zip "$OUT"
echo "Done: $(pwd)/aws_export.zip"
