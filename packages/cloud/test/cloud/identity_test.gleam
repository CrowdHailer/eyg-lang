import argus
import cloud/helpers
import cloud/identity
import gleam/dynamic/decode
import gleam/string
import pog
import youid/uuid

const password = "a long password used only for testing"

pub fn sign_up_stores_a_user_event_and_password_hash_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(user_id) = identity.sign_up(context, email, password)

  // TODO remove as we get better auth queries
  let assert Ok(pog.Returned(rows: [hash], ..)) =
    "SELECT credentials.password_hash
    FROM password_credentials AS credentials
    JOIN users_events AS event ON event.id = credentials.user_id
    WHERE event.id = $1 AND event.kind = 'signed_up'
      AND event.previous_seq IS NULL
      AND event.payload = jsonb_build_object('email', $2::text)"
    |> pog.query
    |> pog.parameter(pog.text(user_id))
    |> pog.parameter(pog.text(email))
    |> pog.returning(decode.field(0, decode.string, decode.success))
    |> pog.execute(context.conn)
  assert string.starts_with(hash, "$argon2id$")
  assert argus.verify(hash, password) == Ok(True)
}

pub fn sign_up_reserves_email_case_insensitively_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  assert identity.sign_up(context, email, "short")
    == Error(identity.InvalidPasswordLength)
  let assert Ok(_) =
    identity.sign_up(context, " " <> string.uppercase(email) <> " ", password)
  assert identity.sign_up(context, email, password)
    == Error(identity.EmailTaken)
}
