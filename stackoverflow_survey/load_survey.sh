#!/usr/bin/env bash
# One-off load of the Stack Overflow Developer Survey (2022-2025) into S3.
# Run in WSL from the folder that holds this file:   bash load_survey.sh
# Needs: curl, python3, sha256sum and the AWS CLI (already set up for you).
set -euo pipefail

BUCKET="s3://${DATA_BUCKET:-dldw-s3-team-amg}"
WORK="$HOME/so_survey_tmp"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$WORK"

# Official file fingerprints (from the Stack Overflow archive on GitHub).
# They prove the download is complete and unchanged.
declare -A SHA=(
  [2022]=adcbfc17e2a91bb8fe5e09665c55e20df3b5b7c69f2cdbad1f6c3771e220f034
  [2023]=828874a3cf0fa1bbb4c3da6a87e5822b8563bbc04b21f9869479480dbcff410c
  [2024]=7f2c2dbf6989d00b80a7351de4bb3af4b52b21cc52d5c947891bbc4f4e5cbe49
  [2025]=2d1f65308877282edfb4470520eabbc08cb499118432a3dcec6a66c086aa2baa
)

for YEAR in 2022 2023 2024 2025; do
  FILE="$WORK/results_$YEAR.csv"
  echo "===== $YEAR: downloading (100-160 MB) ====="
  # Link given on https://survey.stackoverflow.co ("Data (CSV)"); second link is the same file's direct address.
  curl -fL --retry 3 -o "$FILE" "https://github.com/StackExchange/Survey/raw/refs/heads/main/packages/archive/$YEAR/results.csv" \
  || curl -fL --retry 3 -o "$FILE" "https://media.githubusercontent.com/media/StackExchange/Survey/main/packages/archive/$YEAR/results.csv"

  echo "$YEAR: checking the file fingerprint"
  echo "${SHA[$YEAR]}  $FILE" | sha256sum -c -

  echo "$YEAR: uploading the original file to external/"
  aws s3 cp "$FILE" "$BUCKET/external/stackoverflow_survey/year=$YEAR/results.csv" --only-show-errors

  echo "$YEAR: keeping only Germany, Austria, Switzerland"
  python3 -I "$HERE/extract_dach.py" "$YEAR" "$FILE" "$WORK/out_$YEAR"
  aws s3 cp "$WORK/out_$YEAR/respondents.csv" "$BUCKET/curated/stackoverflow_survey/respondents/survey_year=$YEAR/respondents.csv" --only-show-errors
  aws s3 cp "$WORK/out_$YEAR/answers.csv"     "$BUCKET/curated/stackoverflow_survey/answers/survey_year=$YEAR/answers.csv" --only-show-errors

  rm -f "$FILE"   # free disk space; the original is now in S3
done

echo "===== uploading the technology mapping and licence note ====="
aws s3 cp "$HERE/so_item_technology.csv" "$BUCKET/gold_seeds/so_item_technology/so_item_technology.csv" --only-show-errors
aws s3 cp "$HERE/LICENSE_NOTE.txt" "$BUCKET/external/stackoverflow_survey/LICENSE_NOTE.txt" --only-show-errors

echo "Done. Check with:  aws s3 ls $BUCKET/curated/stackoverflow_survey/ --recursive"
