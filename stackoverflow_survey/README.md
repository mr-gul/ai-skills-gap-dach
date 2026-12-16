# Stack Overflow survey: what DACH developers use vs what employers ask for

**New question (BQ5):** Which AI skills do developers in Germany, Austria and Switzerland say they use or want to learn, and how does that compare with what job postings ask for?

- **Supply** comes from the Stack Overflow Developer Survey (2022 to 2025), filtered to DE, AT and CH.
- **Demand** comes from the Adzuna postings already in `gold`.

This is a one-off load, because the survey comes out once a year. Nothing in the daily pipeline, the Lambdas, `github_silver` or the Step Function is touched.

## Files in this folder

| File | What it does |
|---|---|
| `load_survey.sh` | Downloads the 4 yearly files, checks them, uploads them to S3, and keeps only DACH rows |
| `extract_dach.py` | Used by the script above. It only needs plain Python, so there's nothing to install |
| `so_item_technology.csv` | Maps survey answers (for example "Torch/PyTorch") to our list of 62 AI technologies |
| `athena_steps.sql` | 8 steps to paste into the Athena console, one at a time |
| `LICENSE_NOTE.txt` | Licence and credit, uploaded next to the raw data |

## Where the data goes in S3

```
external/stackoverflow_survey/year=2025/results.csv        original file, unchanged (about 140 MB per year)
curated/stackoverflow_survey/respondents/survey_year=2025/respondents.csv   DACH people only (small)
curated/stackoverflow_survey/answers/survey_year=2025/answers.csv          one row per person and answer
gold_seeds/so_item_technology/so_item_technology.csv  the mapping
```

The cleaned files go in a new folder, `curated/`, and not in `silver/`. That way no existing crawler picks them up by accident.

## Step by step

**Step 0: check the crawlers (1 minute).** This makes sure no crawler reads the whole `raw/` folder.

```bash
aws glue get-crawlers --query "Crawlers[].[Name, Targets.S3Targets[].Path]" --output text
```

If any line ends in exactly `s3://dldw-s3-team-amg/raw/` (the whole folder), stop and tell me. If every path points to a subfolder, like `raw/adzuna/...`, carry on.

**Step 1: copy this folder to WSL and run the script (about 10 minutes, about 600 MB download).**

```bash
cd ~/stackoverflow_survey      # wherever you put the files
bash load_survey.sh
```

For each year, it prints which columns it found and how many DACH people there are. If you see `FAILED` on the fingerprint check, the download broke. Run the script again.

**Step 2: Athena.** Open `athena_steps.sql` and run steps 1 to 8 in the Athena query editor, one at a time. Step 4 shows how many people per country and year. Step 7 shows the answer to BQ5.

## How the survey changed between years (checked against the official files)

| Year | AI questions in the file | Columns the script uses |
|---|---|---|
| 2022 | No AI tool question yet. Only ML libraries | `MiscTechHaveWorkedWith` / `WantToWorkWith` (PyTorch, TensorFlow, Keras, scikit-learn, Hugging Face), `NEWCollabTools...` (Jupyter) |
| 2023 | First AI questions | `AISearchHaveWorkedWith` (ChatGPT, Bard, Bing AI), `AIDevHaveWorkedWith` (Copilot, Tabnine, CodeWhisperer), plus MiscTech |
| 2024 | The two AI questions merged into one | `AISearchDevHaveWorkedWith` (ChatGPT, Copilot, Gemini, Claude...), MiscTech (now with mlflow and JAX), `PlatformHaveWorkedWith` (Databricks) |
| 2025 | New model and agent questions. **MiscTech was dropped**, so there's no PyTorch or TensorFlow | `AIModelsHaveWorkedWith` / `WantToWorkWith` (GPT, Claude, Gemini, Llama, Mistral, DeepSeek, Qwen), `DevEnvsHaveWorkedWith` (Cursor, Claude Code, Windsurf), `AIAgentOrchestration` (LangChain, LangGraph, Ollama, CrewAI), `AIAgentKnowledge` (vector databases), `AIAgentObserveSecure` (LangSmith, Langfuse), `AIAgentExternal`, `AgentUsesGeneral` (MCP servers) |

The script doesn't rely on fixed column names. It takes every column that ends in `HaveWorkedWith` or `WantToWorkWith`, plus the five 2025 agent columns, so new or renamed questions still come through. The 2025 agent questions only ask "use", not "want", so `want_share` is empty for those technologies.

29 of our 62 technologies appear in the survey. The rest, like MLOps or RAG as a practice, were never asked about.

A 2026 survey exists, but its data file isn't published yet. When it is, add `2026` to the loop in `load_survey.sh` and to the two `projection.survey_year.values` lines.

## How to read the numbers (important for the presentation)

- `used_share` is the share of DACH survey respondents that year who ticked the technology. People who skipped the question count as "not used", so the numbers are on the low side.
- `demand_share` is the share of collected Adzuna postings that name the technology.
- These two shares come from different groups (developers vs postings), so **compare rankings and quadrants, not the raw percentages.** `gap_label` puts each technology above or below the median of its country on both sides.
- There's a time gap: the survey is from 2025 or earlier, and postings are from Nov 2026 onwards. Say so on the slide.
- For now, Adzuna has mostly German postings, so AT and CH show "No job data for this country yet" until those countries are collected.
- Survey people are self-selected Stack Overflow users, not a random sample of developers.

## Licence

The survey data is under the **Open Database License (ODbL 1.0)**. You can use it, including in this project, if you:
1. **Credit it.** Put "Data: Stack Overflow Developer Survey 2022–2025, Stack Exchange Inc., ODbL 1.0" on the dashboard sheet and the slide.
2. **Share alike.** If you ever publish the derived tables, they have to be under ODbL too.

The survey site lists the licence as ODbL. The GitHub repository's own Apache 2.0 licence covers its code, not the data.

## Dashboard sheet suggestion: "BQ5 AI skills: developers vs employers"

Datasets: `v_bq5_ai_skills_gap` and `v_so_ai_supply_year` (SPICE, like the others; no daily refresh needed for the survey).

| Visual | Type | Fields |
|---|---|---|
| Use vs postings | Horizontal clustered bar | Y: `technology`; Values: `used_share`, `want_share`, `demand_share` (as %); sort by `demand_share` |
| Skill gap map | Scatter | X: `used_share`; Y: `demand_share`; Color: `gap_label`; Label: `technology` |
| What developers used, 2022 to 2025 | Line | X: `survey_year`; Value: `used_share` (%); Color: `technology`; filter 5 to 6 technologies (ChatGPT, Copilot, Claude, PyTorch...) |
| Detail | Table | `technology`, `survey_year_used`, `used_share`, `want_share`, `demand_share`, `gap_label` |

Add a country filter control (`country_name`) applied to all visuals, and a text box with the credit line above.

## Undo

```bash
aws s3 rm s3://dldw-s3-team-amg/external/stackoverflow_survey/ --recursive
aws s3 rm s3://dldw-s3-team-amg/curated/stackoverflow_survey/ --recursive
aws s3 rm s3://dldw-s3-team-amg/gold_seeds/so_item_technology/ --recursive
```

In Athena, run `DROP VIEW gold.v_bq5_ai_skills_gap`, then `DROP VIEW gold.v_so_ai_supply_year`, then `DROP TABLE gold.so_answers`, `DROP TABLE gold.so_respondents` and `DROP TABLE gold.seed_so_item_technology`.
