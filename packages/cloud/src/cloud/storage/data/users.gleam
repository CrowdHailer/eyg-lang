import gleam/dynamic/decode
import pog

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
