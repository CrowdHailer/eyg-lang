import cloud/access
import cloud/apex/context
import cloud/compute/box
import cloud/identity
import gleam/http/request
import gleam/http/response
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import howdy/body
import howdy/content
import howdy/context.{read_body as rb} as _

pub fn json(
  body: json.Json,
  status: Int,
) -> response.Response(content.Content) {
  response.new(status)
  |> response.set_header("content-type", "application/json; charset=utf-8")
  |> response.set_body(content.Text(json.to_string(body)))
}

pub fn status(status: Int) -> response.Response(content.Content) {
  response.new(status)
  |> response.set_body(content.Empty)
}

pub fn reason(
  status: Int,
  reason: String,
) -> response.Response(content.Content) {
  json(json.object([#("reason", json.string(reason))]), status)
}

pub fn box_error(error, missing) {
  case error {
    box.Missing -> reason(404, missing)
    box.Conflict -> reason(409, "Filesystem changes conflict")
    box.Outdated -> reason(409, "Box is busy; retry the edit")
    box.Invalid(errors) -> reason(422, string.join(errors, "\n"))
    box.Failed(message) -> reason(500, message)
  }
}

pub fn unauthorized() {
  reason(401, "The email, password or token is not valid")
}

pub fn authenticate(request, context, then) {
  use user_id <- authenticate_user(request, context)
  then(access.User(user_id))
}

pub fn authenticate_user(request, context: context.Context, then) {
  use token <- bearer(request)
  case identity.authenticate(context.conn, token) {
    Ok(Some(user_id)) -> then(user_id)
    Ok(None) -> unauthorized()
    Error(r) -> reason(500, string.inspect(r))
  }
}

/// The token of the session the request is made in.
pub fn bearer(request, then) {
  case request.get_header(request, "authorization") {
    Ok("Bearer " <> token) -> then(token)
    _ -> unauthorized()
  }
}

/// At this point we assume that a user is part of at most one organisation.
/// Therefor looking up their only organisation from a sessions user id is fine.
pub fn authorize(request, context, then) {
  use client <- authenticate(request, context)
  case access.roles(context.conn, client) {
    Ok([permission]) -> {
      then(permission)
    }
    Ok(_) -> reason(500, string.inspect("must have only one organisation"))
    Error(r) -> reason(500, string.inspect(r))
  }
}

pub fn authorize_user(request, context, then) {
  use permission <- authorize(request, context)
  case permission {
    access.Root(organisation:, ..) -> then(organisation)
    access.WithPolicy(..) -> reason(500, "Not a user")
  }
}

pub fn read_json(request, decoder, then) {
  case rb(request, body.default_limit) {
    Ok(bits) ->
      case json.parse_bits(bits, decoder) {
        Ok(data) -> then(data)
        Error(r) -> reason(421, string.inspect(r))
      }
    Error(r) -> reason(400, string.inspect(r))
  }
}

pub fn read_body(request, then) {
  case rb(request, body.default_limit) {
    Ok(bits) -> then(bits)
    Error(r) -> reason(400, string.inspect(r))
  }
}
