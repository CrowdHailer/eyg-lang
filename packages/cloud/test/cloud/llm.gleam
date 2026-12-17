//// A local Ollama for tests, it streams an answer to what the last message from the user says.
//// A message `hold:` followed by text streams the text and then never finishes.
//// Any other message is answered with itself and the number of messages from the user in the chat.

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
      let #(lines, finish) = chat(read.body)
      stream(request, lines, finish)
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

// The lines of the response and whether it finishes.
fn chat(body) {
  let message = {
    use role <- decode.field("role", decode.string)
    use content <- decode.field("content", decode.string)
    decode.success(#(role, content))
  }
  let assert Ok(messages) =
    json.parse_bits(body, decode.at(["messages"], decode.list(message)))
  let assert Ok(#(_, last)) =
    list.reverse(messages) |> list.find(fn(m) { m.0 == "user" })
  case last {
    "hold:" <> text -> #(words(text), False)
    message -> {
      let count = list.count(messages, fn(m) { m.0 == "user" })
      #(words(message <> " #" <> int.to_string(count)), True)
    }
  }
}

// Stream the content a word at a time.
fn words(text) {
  string.split(text, " ")
  |> list.intersperse(" ")
  |> list.map(fn(content) { line(content, []) })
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
