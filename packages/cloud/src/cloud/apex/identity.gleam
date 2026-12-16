//// The controller for access.

import cloud/access
import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/identity
import gleam/http/response
import gleam/list
import gleam/pair
import gleam/string
import howdy/body

pub fn sign_in(request, context: context.Context) {
  use schema.EmailAndPassword(email:, password:) <- body.json(
    request,
    schema.email_and_password_decoder(),
  )

  case identity.sign_in(context.conn, email, password) {
    Ok(identity.Session(user_id:, session_token:)) ->
      server.json(
        schema.session_to_json(schema.Session(user_id:, token: session_token)),
        200,
      )
    Error(identity.InvalidCredentials) -> server.unauthorized()
    Error(reason) -> server.reason(500, string.inspect(reason))
  }
}

pub fn sign_up(request, context: context.Context) {
  use schema.EmailAndPassword(email:, password:) <- body.json(
    request,
    schema.email_and_password_decoder(),
  )

  case identity.sign_up(context.conn, email, password) {
    Ok(#(user_id, encoded_hash)) ->
      case identity.issue_session(context.conn, user_id, encoded_hash) {
        Ok(identity.Session(user_id:, session_token:)) ->
          server.json(
            schema.session_to_json(schema.Session(
              user_id:,
              token: session_token,
            )),
            201,
          )
        Error(identity.InvalidCredentials) -> server.unauthorized()
        Error(reason) -> server.reason(500, string.inspect(reason))
      }
    Error(identity.InvalidEmail) -> server.reason(422, "The email is not valid")
    Error(identity.InvalidPasswordLength) ->
      server.reason(422, "A password is at least 15 characters")
    Error(identity.EmailTaken) ->
      server.reason(409, "The email already has an account")
    Error(r) -> server.reason(500, string.inspect(r))
  }
}

pub fn me(request, context) {
  use user_id <- server.authenticate_user(request, context)
  case access.user_roles(context.conn, user_id) {
    Ok(roles) ->
      server.json(
        schema.account_to_json(schema.Account(
          user_id:,
          organisations: list.map(roles, pair.first),
        )),
        200,
      )
    Error(r) -> server.reason(500, string.inspect(r))
  }
  |> response.set_header("cache-control", "no-store")
}

/// End the session of the token, ending it again is harmless.
pub fn sign_out(request, context: context.Context) {
  use token <- server.bearer(request)
  case identity.sign_out(context.conn, token) {
    Ok(Nil) -> server.status(204)
    Error(reason) -> server.reason(500, string.inspect(reason))
  }
}
