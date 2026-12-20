//// A local Ollama for tests, it streams an answer to what the last message from the user says.
//// A message `hold:` followed by text streams the text and then never finishes.
//// A message `run:` followed by code blocks separated by `---` is a tool call for each block, one at a time.
//// After the last call it answers with the result of that call.
//// A message `all:` followed by code blocks makes every call in one completion,
//// then answers with the results of the calls, one per line.
//// A message `system:` is answered with the system prompt.
//// A message `busy:` is answered with 503 Service Unavailable, to retry at once.
//// Any other message is answered with itself and the number of messages from the user in the chat.

import gleam/bytes_tree
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import mist
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/ollama

/// Start the server, it is an Ollama provider that answers for any model.
pub fn start() -> provider.Provider {
  let started = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request: request.Request(mist.Connection)) {
      let assert Ok(read) = mist.read_body(request, 10_000_000)
      case chat(read.body) {
        Ok(#(lines, finish)) -> stream(request, lines, finish)
        Error(status) ->
          response.new(status)
          |> response.set_header("retry-after", "0")
          |> response.set_body(mist.Bytes(bytes_tree.new()))
      }
    })
    |> mist.bind("localhost")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(started, port) })
    |> mist.start
  let assert Ok(port) = process.receive(started, 1000)
  let assert Ok(origin) =
    origin.from_string("http://localhost:" <> int.to_string(port))
  provider.Ollama(ollama.Config(origin:, api_key: None))
}

// The lines of the response and whether it finishes, or the status of a response that is not OK.
fn chat(body) {
  let message = {
    use role <- decode.field("role", decode.string)
    use content <- decode.field("content", decode.string)
    decode.success(#(role, content))
  }
  let assert Ok(messages) =
    json.parse_bits(body, decode.at(["messages"], decode.list(message)))
  let #(results, earlier) =
    list.reverse(messages) |> list.split_while(fn(m) { m.0 != "user" })
  let assert [#(_, last), ..] = earlier
  let results = list.filter(results, fn(m) { m.0 == "tool" })
  case last {
    "busy:" <> _ -> Error(503)
    "system:" <> _ -> {
      let assert [#("system", system), ..] = messages
      Ok(#([line(system, [])], True))
    }
    "hold:" <> text -> Ok(#(words(text), False))
    "run:" <> blocks ->
      Ok(case list.drop(string.split(blocks, "\n---\n"), list.length(results)) {
        [code, ..] -> #([line("", [call(code)])], True)
        [] -> {
          let assert [#(_, result), ..] = results
          #(words(result), True)
        }
      })
    "all:" <> blocks ->
      Ok(case results {
        [] -> #(
          [line("", list.map(string.split(blocks, "\n---\n"), call))],
          True,
        )
        _ -> {
          let text =
            list.reverse(results)
            |> list.map(fn(result) { result.1 })
            |> string.join("\n")
          #(words(text), True)
        }
      })
    message -> {
      let count = list.count(messages, fn(m) { m.0 == "user" })
      Ok(#(words(message <> " #" <> int.to_string(count)), True))
    }
  }
}

// Stream the content a word at a time.
fn words(text) {
  string.split(text, " ")
  |> list.intersperse(" ")
  |> list.map(fn(content) { line(content, []) })
}

fn call(code) {
  let arguments = json.object([#("code", json.string(code))])
  let function =
    json.object([#("name", json.string("run")), #("arguments", arguments)])
  json.object([#("function", function)])
}

fn line(content, calls) {
  json.object([
    #(
      "message",
      json.object([
        #("role", json.string("assistant")),
        #("content", json.string(content)),
        #("tool_calls", json.preprocessed_array(calls)),
      ]),
    ),
    #("done", json.bool(False)),
  ])
  |> json.to_string
}

fn done() {
  json.object([
    #(
      "message",
      json.object([
        #("role", json.string("assistant")),
        #("content", json.string("")),
      ]),
    ),
    #("done", json.bool(True)),
  ])
  |> json.to_string
}

type Part {
  Line(String)
  End
}

// Send each line as its own chunk, a little apart, as an llm does.
fn stream(request, lines, finish) {
  mist.chunked(
    request,
    response.new(200)
      |> response.set_header("content-type", "application/x-ndjson"),
    fn(subject) {
      let lines = case finish {
        True -> list.append(lines, [done()])
        False -> lines
      }
      list.index_map(lines, fn(line, i) {
        process.send_after(subject, 5 * { i + 1 }, Line(line))
      })
      case finish {
        True -> {
          process.send_after(subject, 5 * { list.length(lines) + 1 }, End)
          Nil
        }
        False -> Nil
      }
    },
    fn(state, part, connection) {
      case part {
        Line(line) ->
          case mist.send_chunk(connection, <<line:utf8, "\n">>) {
            Ok(Nil) -> mist.ChunkContinue(state)
            Error(Nil) -> mist.ChunkStop
          }
        End -> mist.ChunkStop
      }
    },
  )
}
