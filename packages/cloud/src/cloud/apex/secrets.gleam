//// The controller for the secrets of an organisation.

import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import gleam/bit_array
import gleam/http/request
import gleam/http/response

/// The names of the organisation's secrets, their values are never returned.
pub fn list(request: request.Request(_), context: context.Context) {
  use organisation <- server.authorize_user(request, context)
  let storage = context.storage(context, organisation)
  use names <- respond(compute.secret_names(storage))
  server.json(schema.secrets_to_json(schema.Secrets(names:)), 200)
}

/// The request body is the value of the secret.
pub fn set(
  request: request.Request(_),
  name: String,
  context: context.Context,
) -> response.Response(_) {
  use organisation <- server.authorize_user(request, context)
  let storage = context.storage(context, organisation)
  use bytes <- server.read_body(request)
  case bit_array.to_string(bytes) {
    Ok(value) -> {
      use Nil <- respond(compute.set_secret(storage, name, value))
      server.status(204)
    }
    Error(Nil) -> server.reason(400, "The value is not text")
  }
}

pub fn delete(
  request: request.Request(_),
  name: String,
  context: context.Context,
) -> response.Response(_) {
  use organisation <- server.authorize_user(request, context)
  let storage = context.storage(context, organisation)
  use Nil <- respond(compute.delete_secret(storage, name))
  server.status(204)
}

fn respond(result, next) {
  case result {
    Ok(value) -> next(value)
    Error(error) -> server.box_error(error, "Not found")
  }
}
