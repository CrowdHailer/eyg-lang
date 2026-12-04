--- migration:up

CREATE TABLE users_events (
  id TEXT NOT NULL,
  kind TEXT NOT NULL,
  seq BIGINT GENERATED ALWAYS AS IDENTITY CHECK (seq >= 1),
  previous_seq BIGINT CHECK (previous_seq < seq),
  payload JSONB NOT NULL,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

  PRIMARY KEY (id, seq),
  FOREIGN KEY (id, previous_seq) REFERENCES users_events (id, seq),
  CONSTRAINT user_version_conflict UNIQUE NULLS NOT DISTINCT (id, previous_seq)
);

CREATE UNIQUE INDEX users_events_signup_email ON users_events ((payload->>'email'))
  WHERE kind = 'signed_up';

CREATE TABLE password_credentials (
  user_id TEXT PRIMARY KEY,
  password_hash TEXT NOT NULL
);

--- migration:down

DROP TABLE password_credentials;
DROP TABLE users_events;

--- migration:end
