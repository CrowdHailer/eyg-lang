--- migration:up

CREATE VIEW members_view AS
WITH latest AS (
  SELECT DISTINCT ON (organisation, payload->>'user_id')
    organisation,
    payload->>'user_id' AS user_id,
    payload->>'role' AS role,
    kind
  FROM organisation_events
  WHERE entity_type = 'organisation' AND entity_id = organisation
    AND kind IN ('member_role_set', 'member_removed')
  ORDER BY organisation, payload->>'user_id', seq DESC
)
SELECT organisation, user_id, role
FROM latest
WHERE kind = 'member_role_set';

--- migration:down

DROP VIEW members_view;

--- migration:end
