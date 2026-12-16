-- Classifier audit (proposal: precision on 100 hand-labelled postings).
-- Export this view to CSV, label 'correct' yes/no by hand, and compute precision per term.
CREATE OR REPLACE VIEW gold.v_dq_classifier_sample AS
SELECT pt.job_id, t.technology, pt.matched_term, p.seniority, p.title,
       substr(p.description, 1, 300) AS description_start
FROM gold.posting_technology pt
JOIN gold.stg_adzuna_postings p ON p.job_id = pt.job_id
JOIN gold.dim_technology t ON t.technology_id = pt.technology_id
ORDER BY xxhash64(to_utf8(pt.job_id || CAST(pt.technology_id AS varchar)))
LIMIT 100
