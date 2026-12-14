--- migration:up

CREATE TABLE organisation_events (
  -- Organisation is a partition/tenant key.
  -- Once any events exist for an organisation that organisation exists
  organisation TEXT NOT NULL,
  
  -- All concurrency checks are optimistic concurrency checks at the entity level.
  -- An entity is a terminal or box
  -- Name reservation is a singleton entity.
  -- The name registry entity_id is a UUID configured in code at startup
  entity_type TEXT NOT NULL,
  entity_id TEXT NOT NULL,

  kind TEXT NOT NULL,
  
  -- Table-wide monotonic cursor for lock-free incremental pulls (not per-org gapless).
  -- For lossless pulls use a commit ordered source such as the Write Ahead Log (WAL).
  seq BIGINT GENERATED ALWAYS AS IDENTITY CHECK (seq >= 1),

  -- Previous event seq for the same entity; NULL marks the initial event.
  previous_seq BIGINT CHECK (COALESCE(previous_seq, 0) < seq),
  
  payload JSONB NOT NULL,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  
  PRIMARY KEY (organisation, seq),
  
  -- At most one writer can extend a given version, including the initial NULL.
  -- This ensures a single timeline for an entity.
  -- It also ensures that entities are globally unique
  CONSTRAINT entity_version_conflict UNIQUE NULLS NOT DISTINCT
    (entity_type, entity_id, previous_seq),

  -- This unique constraint is needed for foreign key reference
  UNIQUE (organisation, entity_type, entity_id, seq),
  -- An event can only extend the same entity. NULL starts its history.
  -- Including organisation in the key ensures entity updates remain in a single organisation
  FOREIGN KEY (organisation, entity_type, entity_id, previous_seq)
    REFERENCES organisation_events (organisation, entity_type, entity_id, seq)
);


CREATE VIEW current_boxes AS
WITH roots AS (
  SELECT DISTINCT ON (organisation, entity_id)
    organisation,
    entity_id AS id,
    seq,
    payload->>'root' AS root
  FROM organisation_events
  WHERE entity_type = 'box'
  ORDER BY organisation, entity_id, seq DESC
),
names AS (
  SELECT DISTINCT ON (organisation, payload->>'box')
    organisation,
    payload->>'box' AS id,
    seq,
    payload->>'name' AS name
  FROM organisation_events
  WHERE entity_type = 'organisation'
    AND entity_id = organisation
    AND kind = 'box_renamed'
  ORDER BY organisation, payload->>'box', seq DESC
)
SELECT organisation, id, names.name, roots.seq, roots.root,
       GREATEST(roots.seq, names.seq) AS latest_event_seq
FROM roots
FULL JOIN names USING (organisation, id)
ORDER BY latest_event_seq DESC;

--- migration:down

DROP VIEW current_boxes;
DROP TABLE organisation_events;

--- migration:end
