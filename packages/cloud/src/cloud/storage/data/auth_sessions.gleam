import gleam/dynamic/decode
import pog

pub fn create(
  user_id: String,
  verified_hash: String,
  token_hash: BitArray,
) -> pog.Query(String) {
  // The password credential must still be current when the session is inserted.
  // Signing in is recorded after the user's latest event.
  "WITH session AS (
  INSERT INTO auth_sessions (token_hash, user_id)
  SELECT $1, user_id FROM password_credentials
  WHERE user_id = $2 AND password_hash = $3
  FOR SHARE
  RETURNING user_id
)
INSERT INTO users_events (id, kind, previous_seq, payload)
SELECT user_id, 'signed_in',
  (SELECT MAX(seq) FROM users_events WHERE id = session.user_id),
  '{}'::jsonb
FROM session
RETURNING id"
  |> pog.query
  |> pog.parameter(pog.bytea(token_hash))
  |> pog.parameter(pog.text(user_id))
  |> pog.parameter(pog.text(verified_hash))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

/// Signing out is recorded after the user's latest event, a session that was already deleted records nothing.
pub fn delete(token_hash: BitArray) -> pog.Query(Nil) {
  "WITH session AS (
  DELETE FROM auth_sessions WHERE token_hash = $1
  RETURNING user_id
)
INSERT INTO users_events (id, kind, previous_seq, payload)
SELECT user_id, 'signed_out',
  (SELECT MAX(seq) FROM users_events WHERE id = session.user_id),
  '{}'::jsonb
FROM session"
  |> pog.query
  |> pog.parameter(pog.bytea(token_hash))
}

/// The user of the session with the token, if it has not expired.
pub fn user(token_hash: BitArray) -> pog.Query(String) {
  "SELECT user_id FROM auth_sessions WHERE token_hash = $1 AND expires_at > NOW()"
  |> pog.query
  |> pog.parameter(pog.bytea(token_hash))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}
