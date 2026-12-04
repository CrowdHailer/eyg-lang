--- migration:up

CREATE TABLE auth_sessions (
  token_hash BYTEA PRIMARY KEY,
  user_id TEXT NOT NULL,
  expires_at TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '1 day')
);

--- migration:down

DROP TABLE auth_sessions;

--- migration:end
