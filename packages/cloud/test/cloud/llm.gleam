//// A local Ollama for tests, it does what the last message from the user says.
//// A message `run:` followed by code blocks separated by `---` is a tool call for each block, one at a time.
//// After the last call it answers with the result of that call.
//// A message `all:` followed by code blocks makes every call in one completion,
//// then answers with the results of the calls, one per line.
//// Any other message is answered with itself and the number of messages from the user in the chat.

import gleam/bytes_tree
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import mist
import ogre/origin
import overlay/llm/provider
import overlay/llm/provider/ollama

/// Start the server, the llm is named "test".
pub fn start() -> provider.Llm {
  let started = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request: request.Request(mist.Connection)) {
      let assert Ok(read) = mist.read_body(request, 10_000_000)
      let #(content, calls) = chat(read.body)
      case json.parse_bits(read.body, decode.at(["stream"], decode.bool)) {
        Ok(True) -> stream(request, content, calls)
        _ -> respond(completion(content, calls, None))
      }
    })
    |> mist.bind("localhost")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(started, port) })
    |> mist.start
  let assert Ok(port) = process.receive(started, 1000)
  let origin = origin.Origin(http.Http, "localhost", Some(port))
  provider.Llm(provider.Ollama(ollama.Config(origin, None)), "test")
}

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
  let reply = fn(content, calls) { #(content, calls) }
  case last {
    "run:" <> blocks ->
      case list.drop(string.split(blocks, "\n---\n"), list.length(results)) {
        [code, ..] -> {
          reply("", [call(code)])
        }
        [] -> {
          let assert [#(_, result), ..] = results
          reply(result, [])
        }
      }
    "all:" <> blocks ->
      case results {
        [] -> reply("", list.map(string.split(blocks, "\n---\n"), call))
        _ ->
          list.reverse(results)
          |> list.map(fn(result) { result.1 })
          |> string.join("\n")
          |> reply([])
      }
    message -> {
      let count = list.count(messages, fn(m) { m.0 == "user" })
      reply(message <> " #" <> int.to_string(count), [])
    }
  }
}

fn call(code) {
  let arguments = json.object([#("code", json.string(code))])
  let function =
    json.object([#("name", json.string("run")), #("arguments", arguments)])
  json.object([#("function", function)])
}

fn respond(body) {
  response.new(200)
  |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
}

fn completion(content, calls, done) {
  thought("", content, calls, done)
}

fn thought(thinking, content, calls, done) {
  json.object([
    #(
      "message",
      json.object([
        #("thinking", json.string(thinking)),
        #("content", json.string(content)),
        #("tool_calls", json.preprocessed_array(calls)),
      ]),
    ),
    ..case done {
      Some(done) -> [#("done", json.bool(done))]
      None -> []
    }
  ])
  |> json.to_string
}

// A streamed completion is a line of JSON for each few characters of its content, then a line with the tool calls.
// The reply to a message that starts with `slow:` pauses after each line, so the lines arrive one at a time.
// The reply to a message that starts with `think:` thinks about the message first, and is also slow
// so the thinking is shown before the content arrives.
fn stream(request, content, calls) {
  let pieces = fn(text) {
    string.to_graphemes(text) |> list.sized_chunk(4) |> list.map(string.concat)
  }
  let thinking = case string.starts_with(content, "think:") {
    True ->
      pieces("Thinking about " <> content)
      |> list.map(fn(piece) { thought(piece, "", [], Some(False)) })
    False -> []
  }
  let lines =
    list.flatten([
      thinking,
      pieces(content)
        |> list.map(fn(piece) { completion(piece, [], Some(False)) }),
      [completion("", calls, Some(True))],
    ])
  mist.chunked(
    request,
    response.new(200),
    fn(subject) {
      list.each(lines, fn(line) { process.send(subject, Ok(line <> "\n")) })
      process.send(subject, Error(Nil))
      string.starts_with(content, "slow:")
      || string.starts_with(content, "think:")
    },
    fn(slow, line, connection) {
      case line {
        Ok(line) -> {
          let assert Ok(Nil) = mist.send_chunk(connection, <<line:utf8>>)
          case slow {
            True -> process.sleep(20)
            False -> Nil
          }
          mist.chunk_continue(slow)
        }
        Error(Nil) -> mist.chunk_stop()
      }
    },
  )
}
