//// Laid out similar to how oas_generator would create it, but currently managed by hand

import gleam/dynamic/decode
import gleam/json

/// Credentials when creating a new user account
pub type EmailAndPassword {
  EmailAndPassword(email: String, password: String)
}

pub fn email_and_password_decoder() -> decode.Decoder(EmailAndPassword) {
  use email <- decode.field("email", decode.string)
  use password <- decode.field("password", decode.string)
  decode.success(EmailAndPassword(email:, password:))
}

pub fn email_and_password_to_json(
  email_and_password: EmailAndPassword,
) -> json.Json {
  let EmailAndPassword(email:, password:) = email_and_password
  json.object([
    #("email", json.string(email)),
    #("password", json.string(password)),
  ])
}

pub type Session {
  Session(user_id: String, token: String)
}

pub fn session_decoder() -> decode.Decoder(Session) {
  use user_id <- decode.field("user_id", decode.string)
  use token <- decode.field("token", decode.string)
  decode.success(Session(user_id:, token:))
}

pub fn session_to_json(session: Session) -> json.Json {
  let Session(user_id:, token:) = session
  json.object([
    #("user_id", json.string(user_id)),
    #("token", json.string(token)),
  ])
}
