import cloud/access
import cloud/apex/context
import cloud/identity
import gleam/http/request
import gleam/http/response
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import howdy/content

pub fn json(
  body: json.Json,
  status: Int,
) -> response.Response(content.Content) {
  response.new(status)
  |> response.set_header("content-type", "application/json; charset=utf-8")
  |> response.set_body(content.Text(json.to_string(body)))
}

pub fn reason(
  status: Int,
  reason: String,
) -> response.Response(content.Content) {
  json(json.object([#("reason", json.string(reason))]), status)
}

pub fn unauthorized() {
  reason(401, "The email, password or token is not valid")
}

pub fn authenticate(request, context: context.Context, then) {
  use token <- bearer(request)
  case identity.authenticate(context.conn, token) {
    Ok(Some(session)) -> then(session)
    Ok(None) -> unauthorized()
    Error(r) -> reason(500, string.inspect(r))
  }
}

fn bearer(request, then) {
  case request.get_header(request, "authorization") {
    Ok("Bearer " <> token) -> then(token)
    _ -> unauthorized()
  }
}

/// At this point we assume that a user is part of at most one organisation.
/// Therefor looking up their only organisation from a sessions user id is fine.
pub fn authorize(request, context, then) {
  use user_id <- authenticate(request, context)
  case access.roles(context.conn, user_id) {
    Ok([#(organisation_id, _)]) -> {
      then(organisation_id)
    }
    Ok(_) -> reason(500, string.inspect("must have only one organisation"))
    Error(r) -> reason(500, string.inspect(r))
  }
}
