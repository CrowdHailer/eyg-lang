import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import cloud/compute/box
import cloud/storage
import cloud/storage/data
import gleam/http/request
import gleam/option
import gleam/string

/// Attach a terminal to the box, code is sent to it with a submission.
pub fn attach(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = storage.new(context.conn, organisation, context.bucket)
  case compute.attach_terminal(storage, box) {
    Ok(box.Pointer(id:, sequence:)) -> {
      let cursor = option.unwrap(sequence, 0)
      schema.Terminal(id:, box:, cursor:)
      |> schema.terminal_to_json
      |> server.json(201)
    }
    Error(r) -> server.reason(400, string.inspect(r))
  }
}

pub fn list(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)

  case data.box_terminals(context.conn, organisation, box) {
    Ok(ids) ->
      server.json(schema.terminals_to_json(schema.Terminals(ids:)), 200)
    Error(r) -> server.reason(400, string.inspect(r))
  }
}

pub fn halt(request: request.Request(_), id: String, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let storage = storage.new(context.conn, organisation, context.bucket)
  case compute.halt_terminal(context.terminals, storage, context.hub, id) {
    Ok(_) -> server.status(204)
    Error(_) -> server.status(500)
  }
}
