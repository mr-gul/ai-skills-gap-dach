"""
Fallback when Lambda roles may not use Athena: builds a Step Functions definition
(gold_sfn.json) that runs the same gold SQL with native Athena tasks, so it can use
the role your ELT state machine already has.

    python3 infra/build_gold_sfn.py      # writes infra/gold_sfn.json

Gold tables are Iceberg here: DROP TABLE on an Iceberg table also deletes its data,
so a refresh needs only Athena calls (DROP -> CTAS), no S3 deletes.
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQL = ROOT / "sql"
BUCKET = "dldw-s3-team-amg"
OUTPUT = f"s3://{BUCKET}/athena-results/gold-refresh/"


def read(p: Path) -> str:
    return p.read_text().strip().rstrip(";")


def iceberg(sql: str) -> str:
    # Iceberg in Athena stores timestamps as timestamp(6)
    return sql.replace(" AS timestamp)", " AS timestamp(6))")


steps = [("CreateGoldDb", f"CREATE DATABASE IF NOT EXISTS gold LOCATION 's3://{BUCKET}/gold/'")]
for f in sorted((SQL / "setup").glob("*.sql")):
    steps.append((f"Setup_{f.stem}", read(f)))
for f in sorted((SQL / "tables").glob("*.sql")):
    t = f.stem.split("_", 1)[1]
    steps.append((f"Drop_{t}", f"DROP TABLE IF EXISTS gold.{t}"))
    steps.append((f"Build_{t}",
                  f"CREATE TABLE gold.{t} WITH (table_type = 'ICEBERG', is_external = false, "
                  f"location = 's3://{BUCKET}/gold_iceberg/{t}/', format = 'PARQUET')\nAS\n{iceberg(read(f))}"))
for f in sorted((SQL / "views").glob("*.sql")):
    steps.append((f"View_{f.stem}", read(f)))

states = {}
for i, (name, sql) in enumerate(steps):
    state = {
        "Type": "Task",
        "Resource": "arn:aws:states:::athena:startQueryExecution.sync",
        "Parameters": {"QueryString": sql, "WorkGroup": "primary",
                       "ResultConfiguration": {"OutputLocation": OUTPUT}},
        "Retry": [{"ErrorEquals": ["States.ALL"], "IntervalSeconds": 20, "MaxAttempts": 1}],
        "ResultPath": None,
    }
    if i + 1 < len(steps):
        state["Next"] = steps[i + 1][0]
    else:
        state["End"] = True
    states[name] = state

definition = {"Comment": "TechTracker gold refresh (Athena only)", "StartAt": steps[0][0], "States": states}
out = ROOT / "infra" / "gold_sfn.json"
out.write_text(json.dumps(definition, indent=1))
print(f"Wrote {out} with {len(steps)} steps")

# ELT + gold: the current ELT definition with one extra state after the silver step.
# Gold runs only after silver finished; any gold error is caught, so the ELT run
# still SUCCEEDS and silver is never affected.
original = json.loads((ROOT / "infra" / "elt_definition_ORIGINAL.json").read_text())
merged = json.loads(json.dumps(original))
merged["States"]["ParallelELTPipeline"].pop("End", None)
merged["States"]["ParallelELTPipeline"]["Next"] = "RefreshGold"
merged["States"]["RefreshGold"] = {
    "Type": "Parallel",
    "Branches": [{"StartAt": steps[0][0], "States": states}],
    "ResultPath": None,
    "Catch": [{"ErrorEquals": ["States.ALL"], "ResultPath": None, "Next": "GoldFailedButSilverOk"}],
    "End": True,
}
merged["States"]["GoldFailedButSilverOk"] = {"Type": "Succeed"}
out2 = ROOT / "infra" / "elt_definition_WITH_GOLD.json"
out2.write_text(json.dumps(merged, indent=1))
print(f"Wrote {out2}")
