-- gold.dim_technology_term : every English / German posting search term per technology.
-- term_norm is lower-cased, punctuation turned into spaces and padded with spaces,
-- so matching is whole-word: ' rag ' does not match 'storage'.
WITH t AS (
  SELECT CAST(technology_id AS integer) AS technology_id, terms_en, terms_de
  FROM gold.seed_technology
  WHERE technology_id IS NOT NULL AND technology_id <> ''
),
terms AS (
  SELECT technology_id, 'en' AS term_type, trim(x) AS term FROM t CROSS JOIN UNNEST(split(terms_en, '|')) AS u(x)
  UNION ALL
  SELECT technology_id, 'de', trim(x) FROM t CROSS JOIN UNNEST(split(terms_de, '|')) AS u(x)
)
SELECT DISTINCT
  technology_id,
  term_type,
  lower(term) AS term,
  ' ' || trim(regexp_replace(lower(term), '[^a-z0-9äöüß+#]+', ' ')) || ' ' AS term_norm
FROM terms
WHERE term <> ''
