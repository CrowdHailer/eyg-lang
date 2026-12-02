import gleam/dynamic/decode
import pog

pub fn create(
  user_id: String,
  verified_hash: String,
  token_hash: BitArray,
) -> pog.Query(String) {
  // The password credential must still be current when the session is inserted.
  "INSERT INTO auth_sessions (token_hash, user_id)
  SELECT $1, user_id FROM password_credentials
  WHERE user_id = $2 AND password_hash = $3
  FOR SHARE
  RETURNING user_id"
  |> pog.query
  |> pog.parameter(pog.bytea(token_hash))
  |> pog.parameter(pog.text(user_id))
  |> pog.parameter(pog.text(verified_hash))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

/// The user of the session with the token, if it has not expired.
pub fn user(token_hash: BitArray) -> pog.Query(String) {
  "SELECT user_id FROM auth_sessions WHERE token_hash = $1 AND expires_at > NOW()"
  |> pog.query
  |> pog.parameter(pog.bytea(token_hash))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

/// TODO this doesn't give full audit log over user events.
/// Not needed right now but should be supported.
pub fn delete(token_hash: BitArray) -> pog.Query(Nil) {
  "DELETE FROM auth_sessions WHERE token_hash = $1"
  |> pog.query
  |> pog.parameter(pog.bytea(token_hash))
}
