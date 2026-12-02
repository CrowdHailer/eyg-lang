//// Signing up, in and out through the API. Every other request gives the token as a bearer token,
//// and is to an organisation the token's user is a member of.

import cloud/access
import cloud/apex/api
import cloud/identity
import cloud/service.{type System}
import cloud/storage
import gleam/dynamic/decode
import gleam/http/request
import gleam/http/response.{type Response}
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import howdy/content.{type Content}
import howdy/controller

/// `{"email": email, "password": password}` makes a user and an organisation of their own, its id is the user's.
pub fn sign_up(ctx: controller.Context, system: System) {
  use #(email, password) <- credentials(ctx)
  case identity.sign_up(users(system), email, password) {
    Ok(user) ->
      case access.create_organisation(service.storage(system, user), user) {
        Ok(Nil) -> sign_in_as(system, email, password, 201)
        Error(reason) -> api.reason(500, string.inspect(reason))
      }
    Error(identity.InvalidEmail) -> api.reason(422, "The email is not valid")
    Error(identity.InvalidPasswordLength) ->
      api.reason(422, "A password is at least 15 characters")
    Error(identity.EmailTaken) ->
      api.reason(409, "The email already has an account")
    Error(reason) -> api.reason(500, string.inspect(reason))
  }
}

/// `{"email": email, "password": password}`
pub fn sign_in(ctx: controller.Context, system: System) {
  use #(email, password) <- credentials(ctx)
  sign_in_as(system, email, password, 200)
}

pub fn sign_out(ctx: controller.Context, system: System) {
  use token <- bearer(ctx)
  case identity.sign_out(users(system), token) {
    Ok(Nil) -> api.status(204)
    Error(reason) -> api.reason(500, string.inspect(reason))
  }
}

/// The user the token is for, a request without a valid token is refused.
pub fn me(ctx: controller.Context, system: System) {
  use user <- authenticated(ctx, system)
  api.json(json.object([#("user", json.string(user))]), 200)
}

/// The organisation of the request, its user must be a member of it.
pub fn member(
  ctx: controller.Context,
  system: System,
  organisation: String,
  then: fn(storage.Context) -> Response(Content),
) -> Response(Content) {
  use user <- authenticated(ctx, system)
  let context = service.storage(system, organisation)
  case access.is_member(context, user) {
    Ok(True) -> then(context)
    // An organisation the user is not in is not found, so its id is not confirmed.
    Ok(False) -> api.status(404)
    Error(reason) -> api.reason(500, string.inspect(reason))
  }
}

fn authenticated(ctx, system, then) {
  use token <- bearer(ctx)
  case identity.authenticate(users(system), token) {
    Ok(Some(user)) -> then(user)
    Ok(None) -> unauthorized()
    Error(reason) -> api.reason(500, string.inspect(reason))
  }
}

fn sign_in_as(system, email, password, status) {
  case identity.sign_in(users(system), email, password) {
    Ok(identity.Session(user_id:, session_token:)) ->
      json.object([
        #("token", json.string(session_token)),
        #("user", json.string(user_id)),
        #("organisation", json.string(user_id)),
      ])
      |> api.json(status)
    Error(identity.InvalidCredentials) -> unauthorized()
    Error(reason) -> api.reason(500, string.inspect(reason))
  }
}

// Users are not in an organisation, Identity only uses the connection of the storage.
fn users(system: System) {
  service.storage(system, "")
}

fn credentials(ctx: controller.Context, then) {
  use body <- api.read_json(ctx)
  let decoder = {
    use email <- decode.field("email", decode.string)
    use password <- decode.field("password", decode.string)
    decode.success(#(email, password))
  }
  case decode.run(body, decoder) {
    Ok(credentials) -> then(credentials)
    Error(_) -> api.reason(400, "Expected an email and password")
  }
}

fn bearer(ctx: controller.Context, then) {
  case request.get_header(ctx.request, "authorization") {
    Ok("Bearer " <> token) -> then(token)
    _ -> unauthorized()
  }
}

fn unauthorized() {
  api.reason(401, "The email, password or token is not valid")
}
