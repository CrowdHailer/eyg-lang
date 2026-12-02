//// A terminal runs code in a box. Everything that happens is recorded in its journal.

import cloud/apex/api
import cloud/compute.{type Context}
import cloud/compute/event
import cloud/compute/terminal
import cloud/compute/trace
import cloud/storage
import cloud/storage/data.{type Terminal}
import eyg/ir/dag_json
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import howdy/content
import howdy/controller
import howdy/sse

/// Start a terminal in a new unnamed box.
pub fn start(context: storage.Context) {
  use terminal <- api.try(compute.start_terminal(context))
  api.json(encode(terminal), 201)
}

/// Start a terminal in the box.
pub fn create(box, context: storage.Context) {
  use terminal <- api.try(compute.start_terminal_in_box(context, box))
  api.json(encode(terminal), 201)
}

pub fn list(box, context: storage.Context) {
  use terminals <- api.try(compute.terminals(context, box))
  api.json(json.array(terminals, encode), 200)
}

/// The most recent terminals of the organisation, `?unnamed=true` includes those in unnamed boxes.
pub fn recent(ctx: controller.Context, context: storage.Context) {
  let unnamed =
    request.get_query(ctx.request)
    |> result.unwrap([])
    |> list.key_find("unnamed")
    == Ok("true")
  use listed <- api.try(compute.recent_terminals(context, 50, unnamed))
  json.array(listed, fn(listed: terminal.Listed) {
    json.object([
      #("id", json.string(listed.terminal.id)),
      #("box", json.string(listed.terminal.box)),
      #("box_name", json.nullable(listed.box, json.string)),
      #("at", json.int(listed.at)),
      #("by", case listed.by {
        terminal.Person -> json.string("person")
        terminal.Schedule(name) -> json.string("schedule " <> name)
        terminal.Chat(chat) -> json.string("chat " <> chat)
        terminal.Tool -> json.string("tool")
      }),
    ])
  })
  |> api.json(200)
}

/// The terminal and each submission with what it came to, a submission without an outcome has not finished.
pub fn get(id, context: storage.Context) {
  use history <- api.try(compute.history(context, id))
  use terminal <- api.try(compute.get_terminal(context, id))
  let entries = list.map(history, fn(entry) { entry.1 })
  json.object([
    #("id", json.string(terminal.id)),
    #("box", json.string(terminal.box)),
    #("turns", json.array(turns(entries, []), encode_turn)),
  ])
  |> api.json(200)
}

/// Every entry of the journal as a line of JSON with the time it was recorded.
pub fn export(id, context: storage.Context) {
  use history <- api.try(compute.history(context, id))
  history
  |> list.map(fn(entry) {
    let #(at, entry) = entry
    json.object([#("at", json.int(at)), ..event.fields(entry)])
    |> json.to_string
    <> "\n"
  })
  |> string.concat
  |> content.Text
  |> response.set_body(response.new(200), _)
  |> response.set_header("content-type", "application/x-ndjson")
}

/// Subscribe to the terminal, every entry of its journal is an event, then each new entry as it is recorded.
/// An event is the entry as JSON, its id is the entry's place in the journal.
pub fn subscribe(ctx: controller.Context, id, context: storage.Context) {
  use _ <- api.try(compute.get_terminal(context, id))
  sse.new(fn(stream) {
    process.send(sse.subject(stream), Nil)
    0
  })
  |> sse.on_message(fn(stream, sent, _check) {
    case compute.history(context, id) {
      Ok(history) -> {
        let fresh = list.drop(history, sent)
        let sent =
          list.index_fold(fresh, sent, fn(sent, entry, i) {
            let #(at, entry) = entry
            let event =
              json.object([#("at", json.int(at)), ..event.fields(entry)])
              |> sse.json
              |> sse.id(int.to_string(sent + i + 1))
            let _ = sse.send(stream, event)
            sent
          })
          + list.length(fresh)
        process.send_after(sse.subject(stream), 500, Nil)
        sse.continue(sent)
      }
      Error(_) -> sse.stop()
    }
  })
  |> sse.start(ctx)
}

/// OpenTelemetry spans for the terminal and each of its turns and requests, as OTLP JSON.
pub fn trace(id, context: storage.Context) {
  use history <- api.try(compute.history(context, id))
  trace.encode(id, trace.spans(id, history))
  |> api.json(200)
}

/// A new terminal with the same history, both continue from it independently.
pub fn fork(id, context: storage.Context) {
  use terminal <- api.try(compute.fork_terminal(context, id))
  api.json(encode(terminal), 201)
}

pub fn halt(id, context: Context) {
  use Nil <- api.try(compute.halt_terminal(context, id))
  api.status(204)
}

pub fn clear(id, context: Context) {
  use Nil <- api.try(compute.clear_terminal(context, id))
  api.status(204)
}

/// Run `{"code": code}` or `{"program": program}`, with the program as DAG-JSON,
/// and respond with what it came to. The terminal runs one submission at a time.
pub fn submit(ctx: controller.Context, id, context: Context) {
  use body <- api.read_json(ctx)
  let decoder =
    decode.one_of(
      decode.at(["code"], decode.string) |> decode.map(terminal.Code),
      [
        decode.at(["program"], dag_json.decoder(Nil))
        |> decode.map(terminal.Program),
      ],
    )
  case decode.run(body, decoder) {
    Error(_) -> api.reason(400, "Expected code or a program")
    Ok(input) -> {
      use #(outcome, output) <- api.try(compute.submit(context, id, input))
      api.json(encode_turn(#(input, Some(#(outcome, output)))), 200)
    }
  }
}

// A turn without an outcome has not finished.
fn turns(entries, acc) {
  case entries, acc {
    [], _ -> list.reverse(acc)
    [event.Input(event.Started(code, _), ..), ..entries], _ ->
      turns(entries, [#(terminal.Code(code), None), ..acc])
    [event.Input(event.Submitted(program, _), ..), ..entries], _ ->
      turns(entries, [#(terminal.Program(program), None), ..acc])
    [
      event.Output(stop: event.Finished(_, output) as stop, change:, ..),
      ..entries
    ],
      [#(input, _), ..acc]
    -> {
      let outcome = terminal.outcome(stop, change)
      turns(entries, [#(input, Some(#(outcome, output))), ..acc])
    }
    [event.Input(event.Halted, ..), ..entries], [#(input, _), ..acc] ->
      turns(entries, [#(input, Some(#(Error("halted"), []))), ..acc])
    [_, ..entries], _ -> turns(entries, acc)
  }
}

pub fn encode(terminal: Terminal) {
  json.object([
    #("id", json.string(terminal.id)),
    #("box", json.string(terminal.box)),
  ])
}

fn encode_turn(turn) {
  let #(input, ended) = turn
  json.object([
    case input {
      terminal.Code(code) -> #("code", json.string(code))
      terminal.Program(program) -> #("program", dag_json.to_data_model(program))
    },
    ..case ended {
      None -> [#("finished", json.bool(False))]
      Some(#(outcome, output)) -> [
        #("output", json.array(output, json.string)),
        case outcome {
          Ok(value) -> #("value", json.string(value))
          Error(reason) -> #("error", json.string(reason))
        },
      ]
    }
  ])
}
