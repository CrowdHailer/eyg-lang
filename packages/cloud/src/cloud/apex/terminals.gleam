import cloud/access
import cloud/access/policy
import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute/box
import cloud/compute/ephemeral
import cloud/compute/terminal
import eyg/analysis/type_/binding/debug
import gleam/http/request
import gleam/int
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import touch_grass/harness/computer

/// Attach a terminal to the box, code is sent to it with a submission.
pub fn attach(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  let storage = context.storage(context, organisation)
  use policy <- respond(case permission {
    access.Root(..) -> Ok(policy.unrestricted(computer.effects()))
    access.WithPolicy(policy: name, box_id: b, ..) if b == box ->
      policy.load_policy(storage, box, name)
      |> result.map_error(terminal.BoxError)
    access.WithPolicy(..) -> Error(terminal.BoxError(box.Missing))
  })
  use id <- respond(ephemeral.attach(
    context.terminals,
    box,
    storage,
    context.hub,
    policy,
  ))
  schema.Terminal(id:, box:, cursor: 0)
  |> schema.terminal_to_json
  |> server.json(201)
}

pub fn list(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  ephemeral.list(context.terminals, organisation, box)
  |> schema.Terminals
  |> schema.terminals_to_json
  |> server.json(200)
}

pub fn get(request: request.Request(_), id: String, context: context.Context) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use status <- respond(ephemeral.status(context.terminals, organisation, id))
  schema.TerminalStatus(working: status.working, cursor: status.head)
  |> schema.terminal_status_to_json
  |> server.json(200)
}

pub fn turns(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  let offset = {
    use query <- result.try(request.get_query(request))
    case list.key_find(query, "offset") {
      Ok(value) -> int.parse(value)
      Error(_) -> Ok(0)
    }
  }
  case offset {
    Ok(n) if n >= 0 -> {
      use turns <- respond(ephemeral.turns(
        context.terminals,
        organisation,
        id,
        n,
      ))
      schema.turns_to_json(turns) |> server.json(200)
    }
    _ -> server.reason(400, "Expected a non-negative integer offset")
  }
}

pub fn submit(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use body <- server.read_body(request)
  case json.parse_bits(body, schema.submission_decoder()) {
    Ok(schema.Submission(cursor:, code:)) -> {
      use _ <- respond(ephemeral.submit_code(
        context.terminals,
        organisation,
        id,
        cursor,
        code,
      ))
      server.status(202)
    }
    Error(_) -> server.reason(400, "Expected an integer cursor and string code")
  }
}

pub fn halt(request: request.Request(_), id: String, context: context.Context) {
  use permission <- server.authorize(request, context)
  let organisation = permission.organisation
  use _ <- respond(ephemeral.halt(context.terminals, organisation, id))
  server.status(204)
}

fn respond(result, next) {
  case result {
    Ok(value) -> next(value)
    Error(terminal.WorkerMissing) -> server.reason(404, "Terminal not found")
    Error(terminal.BoxError(reason)) ->
      server.box_error(reason, "Box not found")
    Error(terminal.SyntaxError(reason)) -> server.reason(422, reason)
    Error(terminal.TypeErrors(errors)) ->
      list.map(errors, fn(error) { debug.render_reason(error.1) })
      |> string.join("\n")
      |> server.reason(422, _)
    Error(terminal.Busy) -> server.reason(409, "Terminal is busy")
    Error(terminal.WorkerTimeout) ->
      server.reason(504, "Terminal did not respond")
    Error(terminal.ConcurrencyCheckFailed(..)) ->
      server.reason(409, "Cursor is out of date")
    Error(terminal.DatabaseError(_)) | Error(terminal.WorkerNotStarted(_)) ->
      server.reason(500, "Terminal unavailable")
  }
}
