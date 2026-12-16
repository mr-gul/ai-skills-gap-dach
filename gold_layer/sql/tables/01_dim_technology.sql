-- gold.dim_technology : one row per AI technology (about 60), in 4 groups.
SELECT
  CAST(technology_id AS integer) AS technology_id,
  trim(technology)               AS technology,
  trim(tech_group)               AS tech_group,
  NULLIF(trim(github_area), '')  AS github_area   -- canonical GitHub topic of the ingestion (NULL = not trackable on GitHub)
FROM gold.seed_technology
WHERE technology_id IS NOT NULL AND technology_id <> ''
