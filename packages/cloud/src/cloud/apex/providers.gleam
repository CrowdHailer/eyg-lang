//// The controller for the llm providers of an organisation, chats are with one of them.

import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/assistance
import cloud/storage/data/providers
import gleam/http/request
import gleam/http/response

pub fn list(request: request.Request(_), context: context.Context) {
  use organisation <- server.authorize_user(request, context)
  let storage = context.storage(context, organisation)
  use providers <- respond(assistance.providers(storage))
  server.json(schema.providers_to_json(schema.Providers(providers:)), 200)
}

pub fn set(
  request: request.Request(_),
  name: String,
  context: context.Context,
) -> response.Response(_) {
  use organisation <- server.authorize_user(request, context)
  let storage = context.storage(context, organisation)
  use provider <- server.read_json(request, providers.decoder())
  use Nil <- respond(assistance.set_provider(
    storage,
    providers.Provider(name, provider),
  ))
  server.status(204)
}

pub fn delete(
  request: request.Request(_),
  name: String,
  context: context.Context,
) -> response.Response(_) {
  use organisation <- server.authorize_user(request, context)
  let storage = context.storage(context, organisation)
  use Nil <- respond(assistance.delete_provider(storage, name))
  server.status(204)
}

fn respond(result, next) {
  case result {
    Ok(value) -> next(value)
    Error(error) -> server.box_error(error, "Not found")
  }
}
