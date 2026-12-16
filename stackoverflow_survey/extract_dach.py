"""Reads one Stack Overflow Developer Survey CSV and keeps only Germany, Austria
and Switzerland. Writes two small CSV files:

  respondents.csv : one row per DACH respondent (year, country, job type, AI use)
  answers.csv     : one row per respondent x answer, e.g. "used PyTorch" or "wants Claude"

Only the Python standard library is used, so nothing needs to be installed.
Usage: python3 extract_dach.py <year> <results.csv> <output_folder>
"""
import csv
import os
import sys

COUNTRIES = {"Germany": "de", "Austria": "at", "Switzerland": "ch"}

# 2025 asked a few AI questions as "which do you use" only (no "want" part).
USED_ONLY_COLUMNS = {
    "AIAgentKnowledge",      # vector databases / memory for agents
    "AIAgentOrchestration",  # LangChain, LangGraph, Ollama, ...
    "AIAgentObserveSecure",  # LangSmith, Langfuse, ...
    "AIAgentExternal",       # ChatGPT, Copilot, Claude Code, ...
    "AgentUsesGeneral",      # MCP servers, vector databases, multi-agent
}

# Respondent columns we keep if the year has them (names change between years).
RESPONDENT_COLUMNS = ["MainBranch", "DevType", "YearsCodePro", "WorkExp", "AISelect", "AIAgents"]


def main():
    year, src, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(out_dir, exist_ok=True)
    csv.field_size_limit(sys.maxsize)

    with open(src, newline="", encoding="utf-8-sig", errors="replace") as f:
        reader = csv.DictReader(f)
        header = reader.fieldnames or []

        tech_columns = []  # (column, question, kind)
        for col in header:
            if col.endswith("HaveWorkedWith"):
                tech_columns.append((col, col[: -len("HaveWorkedWith")], "used"))
            elif col.endswith("WantToWorkWith"):
                tech_columns.append((col, col[: -len("WantToWorkWith")], "want"))
            elif col in USED_ONLY_COLUMNS:
                tech_columns.append((col, col, "used"))

        print(f"[{year}] columns found in the file: {len(header)}")
        print(f"[{year}] technology columns used: " + ", ".join(c for c, _, _ in tech_columns))
        missing = [c for c in ["ResponseId", "Country"] if c not in header]
        if missing:
            sys.exit(f"[{year}] STOP: the file has no column {missing}. Send this message to Claude.")

        n_all = n_dach = n_answers = 0
        with open(os.path.join(out_dir, "respondents.csv"), "w", newline="", encoding="utf-8") as fr, \
             open(os.path.join(out_dir, "answers.csv"), "w", newline="", encoding="utf-8") as fa:
            wr = csv.writer(fr, quoting=csv.QUOTE_ALL)
            wa = csv.writer(fa, quoting=csv.QUOTE_ALL)
            wr.writerow(["response_id", "country_code", "main_branch", "dev_type",
                         "years_code_pro", "work_exp", "ai_select", "ai_agents"])
            wa.writerow(["response_id", "country_code", "question", "answer_kind", "item"])

            for row in reader:
                n_all += 1
                cc = COUNTRIES.get((row.get("Country") or "").strip())
                if not cc:
                    continue
                n_dach += 1
                rid = row["ResponseId"]
                wr.writerow([rid, cc] + [(row.get(c) or "").strip() for c in RESPONDENT_COLUMNS])
                for col, question, kind in tech_columns:
                    value = row.get(col) or ""
                    for item in value.split(";"):
                        item = item.strip()
                        if item and item != "NA":
                            wa.writerow([rid, cc, question, kind, item])
                            n_answers += 1

    print(f"[{year}] all respondents: {n_all}, DACH respondents: {n_dach}, answer rows: {n_answers}")


if __name__ == "__main__":
    main()
