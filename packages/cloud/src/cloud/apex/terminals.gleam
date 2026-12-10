//// The controller for terminals, a terminal runs code in a box.

import cloud/apex/api/schema
import cloud/apex/api/server
import cloud/apex/context
import cloud/compute
import cloud/compute/terminal
import cloud/compute/trace
import cloud/storage/data/terminals
import eyg/ir/dag_json
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/result
import gleam/string
import howdy/content
import howdy/controller
import howdy/sse

/// Attach a terminal to the box, code is sent to it with a submission.
pub fn attach(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use compute.Pointer(id:, sequence:) <- server.try(compute.attach_terminal(
    storage,
    box,
  ))
  schema.Terminal(id:, box:, cursor: sequence, turns: [])
  |> schema.terminal_to_json
  |> server.json(201)
}

pub fn list(
  request: request.Request(_),
  box: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use ids <- server.try(compute.box_terminals(storage, box))
  server.json(schema.terminals_to_json(schema.Terminals(ids:)), 200)
}

pub fn get(request: request.Request(_), id: String, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use compute.Transcript(box_id:, cursor:, turns:) <- server.try(
    compute.terminal_transcript(storage, id),
  )
  let turns =
    list.map(turns, fn(turn) {
      let compute.Turn(code:, outcome:) = turn
      schema.Turn(submission: submission(code), outcome:)
    })
  schema.Terminal(id:, box: box_id, cursor:, turns:)
  |> schema.terminal_to_json
  |> server.json(200)
}

/// Run the submission with the variables of earlier code, it is accepted once it is recorded.
/// Respond with the sequence of its event, what it returns is streamed with the terminal's events.
pub fn submit(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use schema.SendCode(cursor:, submission:) <- server.read_json(
    request,
    schema.send_code_decoder(),
  )
  use cursor <- try(compute.submit_code(
    context.terminals,
    storage,
    id,
    cursor,
    code(submission),
  ))
  schema.Cursor(cursor:)
  |> schema.cursor_to_json
  |> server.json(202)
}

/// Stop the code running in the terminal.
pub fn halt(request: request.Request(_), id: String, context: context.Context) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use Nil <- try(compute.halt_terminal(context.terminals, storage, id))
  server.status(204)
}

/// Clear the variables of the code sent to the terminal.
pub fn clear(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use schema.Cursor(cursor:) <- server.read_json(
    request,
    schema.cursor_decoder(),
  )
  use cursor <- try(compute.clear_terminal(
    context.terminals,
    storage,
    id,
    cursor,
  ))
  schema.Cursor(cursor:)
  |> schema.cursor_to_json
  |> server.json(200)
}

/// Stream the events of the terminal after the `after` query parameter, then each event as it is recorded.
/// A client that reconnects is sent the events after the last event it saw.
pub fn events(
  ctx: controller.GuardedContext(_),
  id: String,
  context: context.Context,
) {
  let request = ctx.request
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  let after =
    request.get_header(request, "last-event-id")
    |> result.lazy_or(fn() {
      request.get_query(request)
      |> result.try(list.key_find(_, "after"))
    })
    |> result.try(int.parse)
    |> result.unwrap(0)
  use _transcript <- server.try(compute.terminal_transcript(storage, id))
  sse.new(fn(stream) {
    let subject = sse.subject(stream)
    case
      compute.subscribe_terminal(context.terminals, storage, id, after, subject)
    {
      Ok(Nil) -> Ok(Nil)
      // The message ends the stream, the client connects again.
      Error(reason) -> {
        process.send(subject, #(after, terminals.Cleared))
        Error(reason)
      }
    }
  })
  |> sse.on_message(fn(stream, subscribed, recorded) {
    let #(sequence, event) = recorded
    let event = terminal_event(event)
    case subscribed {
      Ok(Nil) -> {
        let sent =
          sse.json(schema.terminal_event_to_json(event))
          |> sse.id(int.to_string(sequence))
          |> sse.name(schema.terminal_event_name(event))
          |> sse.send(stream, _)
        case sent {
          Ok(Nil) -> sse.continue(subscribed)
          Error(_) -> sse.stop()
        }
      }
      Error(_) -> sse.stop()
    }
  })
  |> sse.start(ctx)
}

fn terminal_event(event) {
  case event, compute.outcome(event) {
    terminals.CodeSubmitted(code:, ..), _ -> schema.Submitted(submission(code))
    _, Some(outcome) -> schema.Concluded(outcome)
    terminals.Cleared, _ -> schema.Cleared
    _, _ -> schema.Progressed
  }
}

// Continue with the value, or respond with the reason the terminal could not be used.
fn try(
  result: Result(a, terminal.Error),
  next: fn(a) -> response.Response(content.Content),
) -> response.Response(content.Content) {
  case result {
    Ok(value) -> next(value)
    Error(terminal.CodeError(reason)) -> server.reason(422, reason)
    Error(terminal.BoxError(reason)) -> server.try(Error(reason), next)
    Error(terminal.ConcurrencyCheckFailed(..)) ->
      server.reason(409, "The terminal has later events, read it again")
    Error(terminal.StillWorking) ->
      server.reason(409, "Busy running other code, halt it or try again")
    Error(terminal.TerminalNotFound) -> server.reason(404, "Not found")
    Error(terminal.DatabaseError(reason)) ->
      server.reason(500, string.inspect(reason))
    Error(terminal.WorkerNotStarted(reason)) ->
      server.reason(500, string.inspect(reason))
  }
}

/// OpenTelemetry spans for the terminal, each piece of code sent to it and each request, as OTLP JSON.
pub fn trace(
  request: request.Request(_),
  id: String,
  context: context.Context,
) {
  use organisation <- server.authorize(request, context)
  let storage = context.storage(context, organisation)
  use timeline <- server.try(compute.terminal_timeline(storage, id))
  trace.encode(id, trace.spans(id, timeline))
  |> server.json(200)
}

// A program is sent to the terminal as DAG-JSON.
fn code(submission) {
  case submission {
    schema.Code(code) -> code
    schema.Program(program) -> dag_json.to_string(program)
  }
}

fn submission(code) {
  case string.starts_with(code, "{") {
    True ->
      case json.parse(code, dag_json.decoder(Nil)) {
        Ok(program) -> schema.Program(program)
        Error(_) -> schema.Code(code)
      }
    False -> schema.Code(code)
  }
}
