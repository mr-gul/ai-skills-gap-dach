-- gold.posting_technology : which technologies each posting names (title + description).
-- matched_term is kept for the 100-posting audit. Descriptions are shortened by Adzuna,
-- so counts are lower bounds.
WITH p AS (
  SELECT job_id,
         ' ' || trim(regexp_replace(lower(COALESCE(title, '') || ' ' || COALESCE(description, '')), '[^a-z0-9äöüß+#]+', ' ')) || ' ' AS txt
  FROM gold.stg_adzuna_postings
),
t AS (
  SELECT technology_id, term, term_norm
  FROM gold.dim_technology_term
  WHERE term_type IN ('en', 'de')
)
SELECT p.job_id, t.technology_id, min(t.term) AS matched_term
FROM p CROSS JOIN t
WHERE strpos(p.txt, t.term_norm) > 0
GROUP BY p.job_id, t.technology_id
