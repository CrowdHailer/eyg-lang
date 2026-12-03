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

  -- Event kinds are formatted `entity.event` i.e. `box.revise`, `box_registry.rename`
  kind TEXT NOT NULL,
  
  -- Table-wide monotonic cursor for lock-free incremental pulls (not per-org gapless).
  -- For lossless pulls use a commit ordered source such as the Write Ahead Log (WAL).
  seq BIGINT GENERATED ALWAYS AS IDENTITY CHECK (seq >= 1),

  -- Previous event seq for the same entity; NULL marks the initial event.
  previous_seq BIGINT CHECK (COALESCE(previous_seq, 0) < seq),
  
  payload JSONB NOT NULL,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  
  PRIMARY KEY (organisation, seq),
  
  -- An event can only extend the same entity. NULL starts its history.
  UNIQUE (organisation, entity_type, entity_id, seq),
  FOREIGN KEY (organisation, entity_type, entity_id, previous_seq)
    REFERENCES organisation_events (organisation, entity_type, entity_id, seq),

  -- Exactly one writer can extend a given version, including the initial NULL.
  CONSTRAINT entity_version_conflict UNIQUE NULLS NOT DISTINCT
    (organisation, entity_type, entity_id, previous_seq)
);


--- migration:down

DROP TABLE organisation_events;

--- migration:end
