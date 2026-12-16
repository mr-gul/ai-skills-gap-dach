CREATE VIEW github_silver.dim_repository AS
SELECT
  repository_id
, full_name
, html_url
, description
, language
, created_at
, stargazers_count
, forks_count
, open_issues_count
, discovered_topics
, first_discovered_at
, last_discovered_at
FROM
  (
   SELECT
     *
   , ROW_NUMBER() OVER (PARTITION BY repository_id ORDER BY dt DESC) rn
   FROM
     github_silver.repositories
) 
WHERE (rn = 1)
;
