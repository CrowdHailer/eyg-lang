//// User identity, password credentials, and authentication sessions.

import argus
import cloud/storage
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

/// Register a user and return their ID.
pub fn sign_up(
  context: storage.Context,
  email: String,
  password: String,
) -> Result(String, SignUpError) {
  let email = normalize_email(email)
  case valid_email(email), valid_password_length(password) {
    False, _ -> Error(InvalidEmail)
    _, False -> Error(InvalidPasswordLength)
    True, True -> {
      use hash <- result.try(
        argus.hash(argus.hasher(), password) |> result.map_error(HashFailed),
      )
      data.sign_up_user(context.conn, email, hash.encoded_hash)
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
  context: storage.Context,
  email: String,
  password: String,
) -> Result(Session, SignInError) {
  let email = normalize_email(email)
  case valid_email(email) && string.byte_size(password) <= max_password_bytes {
    False -> Error(InvalidCredentials)
    True -> {
      use credential <- result.try(
        data.password_credential(context.conn, email)
        |> result.map_error(SignInDatabaseError),
      )
      case credential {
        Some(users.PasswordCredential(user_id:, encoded_hash:)) -> {
          use matches <- result.try(
            argus.verify(encoded_hash, password)
            |> result.map_error(PasswordCheckFailed),
          )
          case matches {
            True -> issue_session(context, user_id, encoded_hash)
            False -> Error(InvalidCredentials)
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
  context: storage.Context,
  session_token: String,
) -> Result(Nil, pog.QueryError) {
  data.revoke_auth_session(context.conn, token_hash(session_token))
}

/// The user signed in with the token, if its session has not ended or expired.
pub fn authenticate(
  context: storage.Context,
  session_token: String,
) -> Result(Option(String), pog.QueryError) {
  data.auth_session_user(context.conn, token_hash(session_token))
}

fn issue_session(context: storage.Context, user_id, verified_hash) {
  let session_token =
    bit_array.base64_url_encode(crypto.strong_random_bytes(32), False)
  use stored <- result.try(
    data.create_auth_session(
      context.conn,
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
      && string.byte_size(email) <= 254
      && list.all(string.to_utf_codepoints(email), fn(point) {
        let code = string.utf_codepoint_to_int(point)
        code > 32 && code != 127
      })
    }
    _ -> False
  }
}

fn valid_password_length(password: String) -> Bool {
  string.byte_size(password) <= max_password_bytes
  && string.length(password) >= 15
}
