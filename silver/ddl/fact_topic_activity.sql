CREATE VIEW github_silver.fact_topic_activity AS
SELECT
  activity_date
, repository_id
, topic
, stargazers_count
, commit_count
FROM
  github_silver.daily_repo_activity
;
