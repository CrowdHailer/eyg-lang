--- migration:up

CREATE TABLE secrets (
  organisation TEXT NOT NULL,
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  sealed TEXT,
  PRIMARY KEY (organisation, id)
);

CREATE VIEW secrets_view AS
SELECT latest.organisation, latest.name, latest.id, secrets.sealed, latest.updated_at
FROM (
  SELECT DISTINCT ON (organisation, payload->>'name')
    organisation, payload->>'name' AS name, (payload->>'id')::UUID AS id,
    recorded_at AS updated_at, kind
  FROM organisation_events
  WHERE entity_type = 'organisation' AND entity_id = organisation
    AND kind IN ('secret_set', 'secret_deleted')
  ORDER BY organisation, payload->>'name', seq DESC
) AS latest
LEFT JOIN secrets ON latest.kind = 'secret_set'
  AND secrets.organisation = latest.organisation AND secrets.id = latest.id;

--- migration:down

DROP VIEW secrets_view;
DROP TABLE secrets;

--- migration:end
