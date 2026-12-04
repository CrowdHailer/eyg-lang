//// User identity and password credentials.

import argus
import cloud/storage
import cloud/storage/data
import gleam/list
import gleam/result
import gleam/string
import pog

pub type SignUpError {
  InvalidEmail
  InvalidPasswordLength
  EmailTaken
  HashFailed(argus.HashError)
  DatabaseError(pog.QueryError)
}

/// Register a user and return their ID.
pub fn sign_up(
  context: storage.Context,
  email: String,
  password: String,
) -> Result(String, SignUpError) {
  let email = email |> string.trim |> string.lowercase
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
  string.byte_size(password) <= 1024 && string.length(password) >= 15
}
