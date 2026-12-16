-- gold.dim_country : DACH countries (postings and OECD); GitHub has no country.
SELECT
  CAST(country_code AS varchar) AS country_code,
  CAST(country_name AS varchar) AS country_name,
  CAST(iso3 AS varchar)         AS iso3,
  CAST(currency AS varchar)     AS currency
FROM (
  VALUES ('de', 'Germany', 'DEU', 'EUR'),
         ('at', 'Austria', 'AUT', 'EUR'),
         ('ch', 'Switzerland', 'CHE', 'CHF')
) AS c (country_code, country_name, iso3, currency)
