import argus
import cloud/helpers
import cloud/identity
import gleam/bit_array
import gleam/crypto
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/pair
import gleam/string
import pog
import youid/uuid

const password = "a long password used only for testing"

pub fn sign_up_stores_a_user_event_and_password_hash_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(#(user_id, _)) = identity.sign_up(context.conn, email, password)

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
  assert identity.sign_up(context.conn, email, "short")
    == Error(identity.InvalidPasswordLength)
  let assert Ok(_) =
    identity.sign_up(
      context.conn,
      " " <> string.uppercase(email) <> " ",
      password,
    )
  assert identity.sign_up(context.conn, email, password)
    == Error(identity.EmailTaken)
}

pub fn sign_in_creates_a_session_for_an_existing_user_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(#(user_id, _)) = identity.sign_up(context.conn, email, password)
  assert session_count(context.conn, user_id) == 0

  let assert Ok(session) =
    identity.sign_in(
      context.conn,
      " " <> string.uppercase(email) <> " ",
      password,
    )
  assert session.user_id == user_id
  assert has_session(context.conn, session)
}

pub fn sign_in_rejects_wrong_passwords_and_unknown_emails_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let unknown_email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(#(user_id, _)) = identity.sign_up(context.conn, email, password)

  assert identity.sign_in(context.conn, email, "an incorrect password")
    == Error(identity.InvalidCredentials)
  assert identity.sign_in(context.conn, unknown_email, password)
    == Error(identity.InvalidCredentials)
  assert session_count(context.conn, user_id) == 0
}

pub fn sign_out_revokes_only_the_supplied_session_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(_) = identity.sign_up(context.conn, email, password)
  let assert Ok(current_session) =
    identity.sign_in(context.conn, email, password)
  let assert Ok(other_session) = identity.sign_in(context.conn, email, password)

  assert identity.sign_out(context.conn, "unrecognised-token") == Ok(Nil)
  assert has_session(context.conn, current_session)
  assert identity.sign_out(context.conn, current_session.session_token)
    == Ok(Nil)
  assert !has_session(context.conn, current_session)
  assert has_session(context.conn, other_session)
  assert identity.sign_out(context.conn, current_session.session_token)
    == Ok(Nil)
}

fn session_count(conn, user_id) -> Int {
  let assert Ok(pog.Returned(rows: [count], ..)) =
    "SELECT COUNT(*) FROM auth_sessions WHERE user_id = $1"
    |> pog.query
    |> pog.parameter(pog.text(user_id))
    |> pog.returning(decode.field(0, decode.int, decode.success))
    |> pog.execute(conn)
  count
}

fn has_session(conn, session: identity.Session) -> Bool {
  let hash =
    crypto.hash(crypto.Sha256, bit_array.from_string(session.session_token))
  let assert Ok(pog.Returned(rows: [exists], ..)) =
    "SELECT EXISTS (
      SELECT 1 FROM auth_sessions
      WHERE user_id = $1 AND token_hash = $2 AND expires_at > NOW()
    )"
    |> pog.query
    |> pog.parameter(pog.text(session.user_id))
    |> pog.parameter(pog.bytea(hash))
    |> pog.returning(decode.field(0, decode.bool, decode.success))
    |> pog.execute(conn)
  exists
}

pub fn the_history_of_a_user_records_signing_in_and_out_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(#(user_id, _)) = identity.sign_up(context.conn, email, password)
  let assert Ok(_) = identity.sign_in(context.conn, email, password)
  assert identity.sign_in(context.conn, email, "wrong")
    == Error(identity.InvalidCredentials)
  // An email no user has is not recorded.
  assert identity.sign_in(context.conn, "x" <> email, password)
    == Error(identity.InvalidCredentials)
  let assert Ok(session) = identity.sign_in(context.conn, email, password)
  let assert Ok(Nil) = identity.sign_out(context.conn, session.session_token)
  // Signing out again records nothing.
  let assert Ok(Nil) = identity.sign_out(context.conn, session.session_token)

  let assert Ok(history) = identity.history(context.conn, user_id)
  assert list.map(history, pair.second)
    == [
      identity.SignedUp,
      identity.SignedIn,
      identity.SignInFailed,
      identity.SignedIn,
      identity.SignedOut,
    ]
  let times = list.map(history, pair.first)
  assert list.sort(times, int.compare) == times
}

pub fn sessions_started_at_the_same_time_are_each_recorded_test() {
  let context = helpers.context()
  let email = uuid.to_string(uuid.v4()) <> "@example.com"
  let assert Ok(#(user_id, hash)) =
    identity.sign_up(context.conn, email, password)
  let done = process.new_subject()
  list.each(list.repeat(Nil, 10), fn(_) {
    process.spawn(fn() {
      process.send(done, identity.issue_session(context.conn, user_id, hash))
    })
  })
  list.each(list.repeat(Nil, 10), fn(_) {
    let assert Ok(Ok(_)) = process.receive(done, 5000)
  })
  let assert Ok(history) = identity.history(context.conn, user_id)
  assert 11 == list.length(history)
}
