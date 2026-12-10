//// User identity, password credentials, and authentication sessions.
////
//// Identities are outside of the organisations and roles/permissions within an organisation
//// For enterprise that wants control of user accounts and/or audit history over logins it is expected they bring their own auth platform.
//// Otherwise the history of a user's account, signing up, in and out and failed attempts to sign in, is in their events.
//// In that case they will not make use of the identity domain at all.
////
//// When a user authenticates their session will track a currently selected organisation, or no organisation if they do not yet have one.
//// This means a user can only follow links to resources if they are working in the same organisation to prevent phishing, accidental copy/pasting of commands.
//// A client should show a UI offering to switch organisation, or request invite access to an organisation.
////
//// A use has to activly log into each organisation on each device, 2FA checks will be applied again.
//// The tokens in the client will be organisation scoped, plus one with no organisation.
//// Before all UI is implemented endpoints can assume that a session with no focused organisation for a user with only one organisation is active in that organisation.

import argus
import cloud/storage/data
import cloud/storage/data/users
import gleam/bit_array
import gleam/crypto
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import pog

const max_password_bytes = 1024

pub type SignUpError {
  InvalidEmail
  InvalidPasswordLength
  EmailTaken
  HashFailed(argus.HashError)
  DatabaseError(pog.QueryError)
}

pub type SignInError {
  InvalidCredentials
  PasswordCheckFailed(argus.HashError)
  SignInDatabaseError(pog.QueryError)
}

pub type Session {
  Session(user_id: String, session_token: String)
}

/// What happened to a user's account.
pub type Event {
  SignedUp
  SignedIn
  SignedOut
  /// The password was wrong. An attempt with an email no user has is not recorded.
  SignInFailed
}

/// Register a user and return their ID.
pub fn sign_up(
  conn: pog.Connection,
  email: String,
  password: String,
) -> Result(#(String, String), SignUpError) {
  let email = normalize_email(email)
  case valid_email(email), valid_password_length(password) {
    False, _ -> Error(InvalidEmail)
    _, False -> Error(InvalidPasswordLength)
    True, True -> {
      use hash <- result.try(
        argus.hash(argus.hasher(), password) |> result.map_error(HashFailed),
      )
      data.sign_up_user(conn, email, hash.encoded_hash)
      |> result.map(fn(id) { #(id, hash.encoded_hash) })
      |> result.map_error(fn(reason) {
        case reason {
          pog.UnexpectedResultType([]) -> EmailTaken
          _ -> DatabaseError(reason)
        }
      })
    }
  }
}

/// Verify the password and issue a session for an existing user.
pub fn sign_in(
  conn: pog.Connection,
  email: String,
  password: String,
) -> Result(Session, SignInError) {
  let email = normalize_email(email)
  case valid_email(email) && byte_size(password) <= max_password_bytes {
    False -> Error(InvalidCredentials)
    True -> {
      use credential <- result.try(
        data.password_credential(conn, email)
        |> result.map_error(SignInDatabaseError),
      )
      case credential {
        Some(users.PasswordCredential(user_id:, encoded_hash:)) -> {
          use matches <- result.try(
            argus.verify(encoded_hash, password)
            |> result.map_error(PasswordCheckFailed),
          )
          case matches {
            True -> issue_session(conn, user_id, encoded_hash)
            False -> {
              use Nil <- result.try(
                data.record_sign_in_failed(conn, user_id)
                |> result.map_error(SignInDatabaseError),
              )
              Error(InvalidCredentials)
            }
          }
        }
        None -> {
          // Spend comparable Argon2 work when no credential exists.
          use _ <- result.try(
            argus.hash(argus.hasher(), password)
            |> result.map_error(PasswordCheckFailed),
          )
          Error(InvalidCredentials)
        }
      }
    }
  }
}

/// Revoke the session tied to this token. Signing out twice is harmless.
pub fn sign_out(
  conn: pog.Connection,
  session_token: String,
) -> Result(Nil, pog.QueryError) {
  data.revoke_auth_session(conn, token_hash(session_token))
}

/// Every event of the user in order, with when it was recorded in microseconds since the Unix epoch.
pub fn history(
  conn: pog.Connection,
  user_id: String,
) -> Result(List(#(Int, Event)), pog.QueryError) {
  use events <- result.map(data.user_events(conn, user_id))
  list.filter_map(events, fn(event) {
    let #(at, kind) = event
    case kind {
      "signed_up" -> Ok(#(at, SignedUp))
      "signed_in" -> Ok(#(at, SignedIn))
      "signed_out" -> Ok(#(at, SignedOut))
      "sign_in_failed" -> Ok(#(at, SignInFailed))
      _ -> Error(Nil)
    }
  })
}

/// Start a session of the user, signing in is recorded with it.
pub fn issue_session(conn: pog.Connection, user_id, verified_hash) {
  let session_token =
    bit_array.base64_url_encode(crypto.strong_random_bytes(32), False)
  use stored <- result.try(
    data.create_auth_session(
      conn,
      user_id,
      verified_hash,
      token_hash(session_token),
    )
    |> result.map_error(SignInDatabaseError),
  )
  case stored {
    Some(user_id) -> Ok(Session(user_id:, session_token:))
    None -> Error(InvalidCredentials)
  }
}

fn token_hash(token: String) -> BitArray {
  crypto.hash(crypto.Sha256, bit_array.from_string(token))
}

fn normalize_email(email: String) -> String {
  email |> string.trim |> string.lowercase
}

fn valid_email(email: String) -> Bool {
  case string.split(email, "@") {
    [local, domain] -> {
      local != ""
      && domain != ""
      && byte_size(email) <= 254
      && list.all(string.to_utf_codepoints(email), fn(point) {
        let code = string.utf_codepoint_to_int(point)
        code > 32 && code != 127
      })
    }
    _ -> False
  }
}

fn valid_password_length(password: String) -> Bool {
  byte_size(password) <= max_password_bytes && string.length(password) >= 15
}

pub fn authenticate(
  conn: pog.Connection,
  session_token: String,
) -> Result(Option(String), pog.QueryError) {
  data.auth_session_user(conn, token_hash(session_token))
}

fn byte_size(string) {
  string
  |> bit_array.from_string()
  |> bit_array.byte_size()
}
