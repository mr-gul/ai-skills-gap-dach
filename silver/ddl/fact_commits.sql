CREATE VIEW github_silver.fact_commits AS
SELECT
  repository_id
, sha
, author_name
, author_date
, message
, comment_count
FROM
  github_silver.commits
;
