//// The events of a chat with an llm about a box, they are enough to continue the chat.
////
//// A turn starts when a message is sent and ends when the llm replies without tool calls.
//// The code of each tool call runs in a terminal made for it, see `cloud/assistance`,
//// and the chat records what each call returned.
//// A message sent while the llm's tool calls run is added to the chat after their results.

import cloud/storage/data/terminals
import gleam/dynamic/decode
import gleam/json
import oas/generator/utils
import overlay/llm/chat
import overlay/llm/tool
import pog

/// The events of a chat, oldest first, each with its sequence.
pub fn history(
  organisation: String,
  chat_id: String,
) -> pog.Query(#(Int, Event)) {
  events("seq", organisation, chat_id)
}

/// The events of a chat, oldest first, each with when it was recorded in microseconds since the Unix epoch.
pub fn timeline(
  organisation: String,
  chat_id: String,
) -> pog.Query(#(Int, Event)) {
  events(terminals.recorded_at, organisation, chat_id)
}

// The first column is the sequence of each event or when it was recorded.
fn events(column, organisation, chat_id) {
  let sql =
    "SELECT " <> column <> ", kind, payload::TEXT FROM organisation_events
WHERE organisation = $1 AND entity_type = 'chat' AND entity_id = $2
ORDER BY seq"
  sql
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(chat_id))
  |> pog.returning({
    use seq <- decode.field(0, decode.int)
    use kind <- decode.field(1, decode.string)
    use event <- decode.field(2, {
      use json <- decode.then(decode.string)
      case json.parse(json, event_decoder(kind)) {
        Ok(event) -> decode.success(event)
        Error(_) -> decode.failure(Cancelled, "chat event " <> kind)
      }
    })
    decode.success(#(seq, event))
  })
}

/// A chat's events as they are read, they are recorded with the events of the organisation.
pub type Event {
  /// The first message, a chat is with an llm about a box.
  Started(box_id: String, llm: String, message: String)
  Sent(message: String)
  Replied(completion: chat.Completion(tool.Call))
  /// What the code of a tool call returned or why it failed.
  Returned(call: String, result: Result(String, String))
  /// The llm could not be asked, the turn ends.
  Failed(reason: String)
  /// The turn was cancelled, the tool calls running are halted.
  Cancelled
}

fn event_decoder(kind) {
  case kind {
    "started" -> {
      use box_id <- decode.field("box_id", decode.string)
      use llm <- decode.field("llm", decode.string)
      use message <- decode.field("message", decode.string)
      decode.success(Started(box_id:, llm:, message:))
    }
    "sent" -> {
      use message <- decode.field("message", decode.string)
      decode.success(Sent(message:))
    }
    "replied" -> {
      use completion <- decode.field("completion", completion_decoder())
      decode.success(Replied(completion:))
    }
    "returned" -> {
      use call <- decode.field("call", decode.string)
      use result <- decode.then(
        decode.one_of(decode.at(["value"], decode.string) |> decode.map(Ok), [
          decode.at(["error"], decode.string) |> decode.map(Error),
        ]),
      )
      decode.success(Returned(call:, result:))
    }
    "failed" -> {
      use reason <- decode.field("reason", decode.string)
      decode.success(Failed(reason:))
    }
    "cancelled" -> decode.success(Cancelled)
    _ -> decode.failure(Cancelled, "chat event kind")
  }
}

/// The chats started in a box, the most recently started first.
pub fn for_box(organisation: String, box_id: String) -> pog.Query(String) {
  "SELECT entity_id FROM organisation_events
WHERE organisation = $1 AND entity_type = 'chat' AND kind = 'started'
AND payload ->> 'box_id' = $2
ORDER BY seq DESC"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(box_id))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

pub fn completion_to_json(completion: chat.Completion(tool.Call)) -> json.Json {
  json.object([
    #("thinking", json.string(completion.thinking)),
    #("content", json.string(completion.content)),
    #("tool_calls", json.array(completion.tool_calls, call_to_json)),
  ])
}

pub fn completion_decoder() -> decode.Decoder(chat.Completion(tool.Call)) {
  use thinking <- decode.field("thinking", decode.string)
  use content <- decode.field("content", decode.string)
  use tool_calls <- decode.field("tool_calls", decode.list(call_decoder()))
  decode.success(chat.Completion(thinking:, content:, tool_calls:))
}

fn call_to_json(call: tool.Call) {
  json.object([
    #("id", json.string(call.id)),
    #("name", json.string(call.function.name)),
    #("arguments", utils.fields_to_json(call.function.arguments)),
  ])
}

fn call_decoder() {
  use id <- decode.field("id", decode.string)
  use name <- decode.field("name", decode.string)
  use arguments <- decode.field("arguments", utils.fields_decoder())
  decode.success(tool.Call(id, tool.FunctionCall(name, arguments)))
}
