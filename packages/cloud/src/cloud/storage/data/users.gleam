import gleam/dynamic/decode
import pog

pub type PasswordCredential {
  PasswordCredential(user_id: String, encoded_hash: String)
}

pub fn create_with_password(user_id, email, encoded_hash) {
  // The event and credential are created together or not at all.
  "WITH new_user AS (
  INSERT INTO users_events (id, kind, payload)
  VALUES ($1, 'signed_up', jsonb_build_object('email', $2::text))
  ON CONFLICT ((payload->>'email')) WHERE kind = 'signed_up' DO NOTHING
  RETURNING id
)
INSERT INTO password_credentials (user_id, password_hash)
SELECT id, $3 FROM new_user
RETURNING user_id"
  |> pog.query
  |> pog.parameter(pog.text(user_id))
  |> pog.parameter(pog.text(email))
  |> pog.parameter(pog.text(encoded_hash))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

pub fn password_credential(email: String) -> pog.Query(PasswordCredential) {
  "SELECT e.id, c.password_hash
  FROM users_events AS e
  JOIN password_credentials AS c ON c.user_id = e.id
  WHERE e.kind = 'signed_up' AND e.payload->>'email' = $1"
  |> pog.query
  |> pog.parameter(pog.text(email))
  |> pog.returning({
    use user_id <- decode.field(0, decode.string)
    use encoded_hash <- decode.field(1, decode.string)
    decode.success(PasswordCredential(user_id:, encoded_hash:))
  })
}

/// Record a failed sign in after the user's latest event.
pub fn sign_in_failed(user_id: String) -> pog.Query(Nil) {
  "INSERT INTO users_events (id, kind, previous_seq, payload)
  SELECT $1, 'sign_in_failed', MAX(seq), '{}'::jsonb
  FROM users_events WHERE id = $1"
  |> pog.query
  |> pog.parameter(pog.text(user_id))
}

/// Every event of the user in order, with when it was recorded in microseconds since the Unix epoch, and its kind.
pub fn events(user_id: String) -> pog.Query(#(Int, String)) {
  "SELECT (EXTRACT(EPOCH FROM recorded_at) * 1000000)::BIGINT, kind
  FROM users_events WHERE id = $1
  ORDER BY seq"
  |> pog.query
  |> pog.parameter(pog.text(user_id))
  |> pog.returning({
    use at <- decode.field(0, decode.int)
    use kind <- decode.field(1, decode.string)
    decode.success(#(at, kind))
  })
}
