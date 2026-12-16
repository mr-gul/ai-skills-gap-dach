-- gold.dim_country : DACH countries (postings and OECD); GitHub has no country.
SELECT * FROM (
  VALUES ('de', 'Germany', 'DEU', 'EUR'),
         ('at', 'Austria', 'AUT', 'EUR'),
         ('ch', 'Switzerland', 'CHE', 'CHF')
) AS c (country_code, country_name, iso3, currency)
