"""
Skills-gap dashboard (free alternative to QuickSight). Reads the gold tables through Athena.

    pip install streamlit awswrangler plotly
    streamlit run dashboard/streamlit_app.py

Uses your normal AWS CLI credentials (us-east-1). Every query reads a small gold table,
and results are cached for an hour, so Athena cost stays at cents.
"""
import awswrangler as wr
import pandas as pd
import plotly.express as px
import plotly.graph_objects as go
import streamlit as st

REGION = "us-east-1"
GOLD_DB = "gold"
S3_OUTPUT = "s3://dldw-s3-team-amg/athena-results/dashboard/"

# Palette (validated, colorblind-safe order). Diverging: red = under-supplied, blue = over-supplied.
SERIES = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
POS, NEG, NEUTRAL = "#ec4647", "#257de0", "#9c9c9c"

st.set_page_config(page_title="Tech skills gap", layout="wide")


@st.cache_data(ttl=3600, show_spinner="Querying Athena...")
def q(sql: str) -> pd.DataFrame:
    import boto3

    return wr.athena.read_sql_query(
        sql, database=GOLD_DB, s3_output=S3_OUTPUT, ctas_approach=False,
        boto3_session=boto3.Session(region_name=REGION),
    )


def layout(fig, height=420):
    fig.update_layout(
        height=height, margin=dict(l=10, r=10, t=40, b=10),
        plot_bgcolor="rgba(0,0,0,0)", paper_bgcolor="rgba(0,0,0,0)",
        legend=dict(orientation="h", y=1.08, x=0),
        hoverlabel=dict(bgcolor="white"),
    )
    fig.update_xaxes(showgrid=False)
    fig.update_yaxes(gridcolor="rgba(128,128,128,0.15)", zeroline=False)
    return fig


st.title("Tech skills: what developers build vs. what employers hire for")
st.caption("Supply = active GitHub repos per topic. Demand = Adzuna job postings per topic. "
           "Topics come from keyword matching, so German postings may be under-counted.")

summary = q("SELECT * FROM topic_gap_summary ORDER BY gap_index DESC")

# ---- KPI row -------------------------------------------------------------------
if not summary.empty:
    c1, c2, c3, c4 = st.columns(4)
    c1.metric("Topics compared", f"{len(summary)}")
    c2.metric("Job postings (last 4 weeks)", f"{int(summary.job_postings.sum()):,}")
    top = summary.iloc[0]
    c3.metric("Most under-supplied", top.topic, f"gap {top.gap_index:+.2f}")
    bottom = summary.iloc[-1]
    c4.metric("Most over-supplied", bottom.topic, f"gap {bottom.gap_index:+.2f}", delta_color="inverse")
    st.caption(f"Window: weeks {summary.window_start.min()} to {summary.window_end.max()}")

tab1, tab2, tab3, tab4 = st.tabs(["Skills gap", "Weekly trend", "GitHub since 2019", "DevGPT (2023)"])

# ---- 1. Gap ranking + demand vs supply scatter ---------------------------------
with tab1:
    left, right = st.columns([3, 2])
    with left:
        df = summary.sort_values("gap_index")
        fig = go.Figure(go.Bar(
            x=df.gap_index, y=df.topic, orientation="h",
            marker_color=[POS if v >= 0.2 else NEG if v <= -0.2 else NEUTRAL for v in df.gap_index],
            customdata=df[["job_postings", "demand_share", "supply_share", "gap_label"]],
            hovertemplate="<b>%{y}</b><br>Gap index %{x:+.2f}<br>%{customdata[3]}"
                          "<br>Demand share %{customdata[1]:.1%}<br>Supply share %{customdata[2]:.1%}"
                          "<br>Postings %{customdata[0]:,}<extra></extra>",
        ))
        fig.add_vline(x=0, line_color=NEUTRAL, line_width=1)
        fig.update_xaxes(range=[-1, 1], title="Gap index (−1 developer-heavy … +1 employer-heavy)")
        st.plotly_chart(layout(fig, 30 * len(df) + 120).update_layout(
            title="Skills gap index by topic, last 4 complete weeks"), use_container_width=True)
    with right:
        mx = float(max(summary.demand_share.max(), summary.supply_share.max())) * 1.1 if not summary.empty else 1
        fig = px.scatter(summary, x="supply_share", y="demand_share", text="topic",
                         hover_data={"gap_index": ":+.2f", "job_postings": ":,"})
        fig.update_traces(marker=dict(size=10, color=SERIES[0], line=dict(color="white", width=2)),
                          textposition="top center")
        fig.add_shape(type="line", x0=0, y0=0, x1=mx, y1=mx, line=dict(color=NEUTRAL, dash="dot"))
        fig.update_xaxes(tickformat=".0%", title="Share of active GitHub repos", range=[0, mx])
        fig.update_yaxes(tickformat=".0%", title="Share of job postings", range=[0, mx])
        st.plotly_chart(layout(fig).update_layout(
            title="Demand share vs. supply share (above the line = under-supplied)"),
            use_container_width=True)
    with st.expander("Table view"):
        st.dataframe(summary, use_container_width=True)

# ---- 2. Weekly trend for chosen topics ----------------------------------------
with tab2:
    weekly = q("SELECT week_start, topic, job_postings, active_repos, demand_share, supply_share, gap_index "
               "FROM skill_gap_weekly WHERE is_complete_week ORDER BY week_start")
    topics = sorted(weekly.topic.unique()) if not weekly.empty else []
    default = list(summary.topic.head(3)) if not summary.empty else topics[:3]
    picked = st.multiselect("Topics (max 3)", topics, default=default, max_selections=3)
    sub = weekly[weekly.topic.isin(picked)]
    color_map = {t: SERIES[i % len(SERIES)] for i, t in enumerate(topics)}  # colour follows the topic
    a, b = st.columns(2)
    fig = px.line(sub, x="week_start", y="demand_share", color="topic", markers=True, color_discrete_map=color_map)
    a.plotly_chart(layout(fig.update_yaxes(tickformat=".0%", title="Share of job postings"))
                   .update_layout(title="Weekly demand share"), use_container_width=True)
    fig = px.line(sub, x="week_start", y="supply_share", color="topic", markers=True, color_discrete_map=color_map)
    b.plotly_chart(layout(fig.update_yaxes(tickformat=".0%", title="Share of active repos"))
                   .update_layout(title="Weekly supply share"), use_container_width=True)
    st.caption("Adzuna has no history on the free API, so weekly demand starts when ingestion started.")

# ---- 3. Long-run GitHub trend -------------------------------------------------
with tab3:
    trend = q("SELECT month_start, topic, commits, active_repos, commit_share, yoy_commit_growth "
              "FROM github_trend_monthly WHERE is_complete_month ORDER BY month_start")
    if not trend.empty:
        top_topics = trend.groupby("topic").commits.sum().nlargest(8).index.tolist()
        chosen = st.multiselect("Topics", sorted(trend.topic.unique()), default=top_topics[:4], max_selections=8)
        all_topics = sorted(trend.topic.unique())
        cmap = {t: SERIES[i % len(SERIES)] for i, t in enumerate(all_topics)}
        fig = px.line(trend[trend.topic.isin(chosen)], x="month_start", y="commit_share", color="topic",
                      color_discrete_map=cmap)
        st.plotly_chart(layout(fig.update_yaxes(tickformat=".0%", title="Share of tracked commits"))
                        .update_layout(title="Monthly share of GitHub commits by topic, since 2019"),
                        use_container_width=True)
        st.caption("Based on the tracked repositories only, so this shows relative trends, not all of GitHub.")

# ---- 4. DevGPT -----------------------------------------------------------------
with tab4:
    try:
        dg = q("SELECT * FROM devgpt_topic_mix ORDER BY devgpt_prompts DESC LIMIT 15")
        long = dg.melt(id_vars="topic", value_vars=["devgpt_share", "github_share_2023"],
                       var_name="source", value_name="share")
        long["source"] = long.source.map({"devgpt_share": "ChatGPT prompts (DevGPT)",
                                          "github_share_2023": "GitHub active repos"})
        fig = px.bar(long, x="share", y="topic", color="source", barmode="group", orientation="h",
                     color_discrete_sequence=SERIES[:2])
        fig.update_xaxes(tickformat=".0%", title="Share of topic mentions")
        st.plotly_chart(layout(fig, 500).update_layout(
            title="Topic mix in ChatGPT prompts vs. GitHub, Jul to Oct 2023"), use_container_width=True)
    except Exception:
        st.info("devgpt_topic_mix is not built yet (it is enabled after the DevGPT columns are confirmed).")
