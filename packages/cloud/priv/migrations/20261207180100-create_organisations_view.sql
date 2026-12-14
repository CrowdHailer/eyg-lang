--- migration:up

CREATE VIEW organisations_view AS
SELECT DISTINCT ON (organisation)
  organisation,
  seq,
  recorded_at AS last_modified
FROM organisation_events
WHERE entity_type = 'organisation'
ORDER BY organisation, seq DESC;

--- migration:down

DROP VIEW organisations_view;

--- migration:end
