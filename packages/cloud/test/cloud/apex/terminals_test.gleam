import cloud/apex/api/client
import cloud/apex/api/schema
import cloud/helpers
import cloud/web
import eyg/ir/tree as ir
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/option.{None, Some}
import gleam/result
import howdy/sse
import howdy/testing
import ogre/operation

pub fn run_code_in_a_terminal_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(terminal) =
    client.attach_terminal_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.attach_terminal_response
  assert [] == terminal.turns
  let events =
    client.terminal_events_operation(token, terminal.id, terminal.cursor)
    |> helpers.open_events(context)
  // The submission is accepted once it is recorded, what it returns is streamed.
  let code = schema.Code("let x = 5")
  let assert Ok(schema.Cursor(submitted)) =
    client.submit_operation(token, terminal.id, terminal.cursor, code)
    |> helpers.dispatch(context)
    |> client.submit_response
  assert Ok(#(submitted, schema.Submitted(code))) == next_event(events)
  let assert Ok(#(cursor, schema.Concluded(Ok("")))) = next_event(events)
  // A program uses the variables of earlier code.
  let program = schema.Program(ir.add(ir.variable("x"), ir.integer(1)))
  let assert Ok(schema.Cursor(_)) =
    client.submit_operation(token, terminal.id, cursor, program)
    |> helpers.dispatch(context)
    |> client.submit_response
  let assert Ok(#(_, schema.Submitted(_))) = next_event(events)
  let assert Ok(#(cursor, schema.Concluded(Ok("6")))) = next_event(events)
  testing.close_events(events)

  let started = schema.Turn(code, Some(Ok("")))
  let turn = schema.Turn(program, Some(Ok("6")))
  assert Ok(schema.Terminal(terminal.id, box.id, cursor, [started, turn]))
    == client.get_terminal_operation(token, terminal.id)
    |> helpers.dispatch(context)
    |> client.get_terminal_response
  assert Ok(schema.Terminals([terminal.id]))
    == client.list_terminals_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.list_terminals_response

  // The terminal and each piece of code sent to it are spans of one trace.
  let response =
    client.terminal_trace_operation(token, terminal.id)
    |> helpers.dispatch(context)
  assert 200 == response.status
  let assert Ok([[["terminal", "run", "run"]]]) =
    json.parse_bits(response.body, span_names())
}

// A client that reconnects is sent the events after the last one it saw.
pub fn stream_the_events_after_the_last_event_seen_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(terminal) =
    client.attach_terminal_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.attach_terminal_response
  let assert #(cursor, Ok("1")) =
    run(context, token, terminal.id, terminal.cursor, schema.Code("1"))
  let events =
    client.terminal_events_operation(token, terminal.id, 0)
    |> operation.set_header("last-event-id", int.to_string(cursor - 1))
    |> helpers.open_events(context)
  assert Ok(#(cursor, schema.Concluded(Ok("1")))) == next_event(events)
  testing.close_events(events)
  let response =
    client.terminal_events_operation(token, "missing", 0)
    |> helpers.dispatch(context)
  assert 404 == response.status
}

// Submit code and wait for what it returns, with the terminal's cursor after it.
fn run(context, token, id, cursor, submission) {
  let events =
    client.terminal_events_operation(token, id, cursor)
    |> helpers.open_events(context)
  let assert Ok(schema.Cursor(_)) =
    client.submit_operation(token, id, cursor, submission)
    |> helpers.dispatch(context)
    |> client.submit_response
  let concluded = concluded(events)
  testing.close_events(events)
  concluded
}

fn concluded(events) {
  case next_event(events) {
    Ok(#(cursor, schema.Concluded(outcome))) -> #(cursor, outcome)
    Ok(_) -> concluded(events)
    Error(reason) -> panic as reason
  }
}

fn next_event(events) {
  use sse.Event(data:, name:, id:, ..) <- result.try(
    testing.next_event(events) |> result.replace_error("no event"),
  )
  client.terminal_event(id, name, data)
}

// The names of the spans of an OTLP export.
pub fn span_names() {
  decode.at(["name"], decode.string)
  |> decode.list
  |> decode.at(["spans"], _)
  |> decode.list
  |> decode.at(["scopeSpans"], _)
  |> decode.list
  |> decode.at(["resourceSpans"], _)
}

// Code sent after an older cursor was sent without seeing the terminal's latest code.
pub fn code_is_sent_after_the_latest_cursor_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(terminal) =
    client.attach_terminal_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.attach_terminal_response
  let assert Ok(_) =
    client.submit_operation(
      token,
      terminal.id,
      terminal.cursor,
      schema.Code("let x = 5"),
    )
    |> helpers.dispatch(context)
    |> client.submit_response
  let response =
    client.submit_operation(
      token,
      terminal.id,
      terminal.cursor,
      schema.Code("let x = 6"),
    )
    |> helpers.dispatch(context)
  assert 409 == response.status
}

pub fn halt_a_terminal_waiting_for_a_response_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let arrived = process.new_subject()
  let port = web.holding(arrived)
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(schema.Terminal(id:, cursor:, ..)) =
    client.attach_terminal_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.attach_terminal_response
  let code = schema.Code(web.get(port, "/hold"))
  let assert Ok(schema.Cursor(submitted)) =
    client.submit_operation(token, id, cursor, code)
    |> helpers.dispatch(context)
    |> client.submit_response
  let assert Ok(release) = process.receive(arrived, 1000)
  // The code is running.
  let assert Ok(schema.Terminal(turns: [schema.Turn(running, None)], ..)) =
    client.get_terminal_operation(token, id)
    |> helpers.dispatch(context)
    |> client.get_terminal_response
  assert code == running

  let response =
    client.halt_terminal_operation(token, id)
    |> helpers.dispatch(context)
  assert 204 == response.status
  process.send(release, Nil)
  let events =
    client.terminal_events_operation(token, id, submitted)
    |> helpers.open_events(context)
  assert #(submitted + 2, Error("halted")) == concluded(events)
  testing.close_events(events)
}

pub fn clear_a_terminal_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(terminal) =
    client.attach_terminal_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.attach_terminal_response
  let #(cursor, _) =
    run(context, token, terminal.id, terminal.cursor, schema.Code("let x = 5"))
  let assert Ok(schema.Cursor(cursor:)) =
    client.clear_terminal_operation(token, terminal.id, cursor)
    |> helpers.dispatch(context)
    |> client.clear_terminal_response
  // Code is checked before it is accepted, the variable is not found.
  let response =
    client.submit_operation(token, terminal.id, cursor, schema.Code("x"))
    |> helpers.dispatch(context)
  assert 422 == response.status
}

pub fn terminals_are_in_a_box_of_the_organisation_test() {
  let context = helpers.apex_context()
  let #(token, _) = helpers.member(context.conn)
  let response =
    client.attach_terminal_operation(token, "missing")
    |> helpers.dispatch(context)
  assert 404 == response.status
  let response =
    client.get_terminal_operation(token, "missing")
    |> helpers.dispatch(context)
  assert 404 == response.status

  // A terminal in use is not found by a member of another organisation.
  let assert Ok(box) =
    client.create_box_operation(token, "home")
    |> helpers.dispatch(context)
    |> client.create_box_response
  let assert Ok(terminal) =
    client.attach_terminal_operation(token, box.id)
    |> helpers.dispatch(context)
    |> client.attach_terminal_response
  let #(cursor, _) =
    run(context, token, terminal.id, terminal.cursor, schema.Code("1"))
  let #(other, _) = helpers.member(context.conn)
  let response =
    client.submit_operation(other, terminal.id, cursor, schema.Code("2"))
    |> helpers.dispatch(context)
  assert 404 == response.status
}
