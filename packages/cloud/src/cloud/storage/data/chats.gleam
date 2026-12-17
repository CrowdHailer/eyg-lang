//// The events of a chat with an llm about a box, they are enough to continue the chat.
////
//// A reply starts when a message is sent and ends when the llm replies without tool calls.
//// The code of each tool call runs in a terminal of the box, see `cloud/assistance/chat`,
//// and the chat records what each call returned, in the order of the calls.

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
  "SELECT seq, kind, payload::TEXT FROM organisation_events
WHERE organisation = $1 AND entity_type = 'chat' AND entity_id = $2
ORDER BY seq"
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
  /// A chat is with a model of one of the organisation's providers about a box, messages are sent after it starts.
  /// The code of the llm's tool calls runs with the box's policy named `policy`.
  Started(box_id: String, provider: String, model: String, policy: String)
  Sent(message: String)
  Replied(completion: chat.Completion(tool.Call))
  /// What the code of a tool call returned or why it failed, as told to the llm.
  Returned(call: String, text: String)
  /// The reply failed, such as when the llm could not be asked.
  Failed(reason: String)
  /// The reply was cancelled, the code running for it is halted.
  Cancelled
}

pub fn event_kind(event: Event) -> String {
  case event {
    Started(..) -> "started"
    Sent(..) -> "sent"
    Replied(..) -> "replied"
    Returned(..) -> "returned"
    Failed(..) -> "failed"
    Cancelled -> "cancelled"
  }
}

pub fn event_to_json(event: Event) -> json.Json {
  case event {
    Started(box_id:, provider:, model:, policy:) ->
      json.object([
        #("box_id", json.string(box_id)),
        #("provider", json.string(provider)),
        #("model", json.string(model)),
        #("policy", json.string(policy)),
      ])
    Sent(message:) -> json.object([#("message", json.string(message))])
    Replied(completion:) ->
      json.object([#("completion", completion_to_json(completion))])
    Returned(call:, text:) ->
      json.object([#("call", json.string(call)), #("text", json.string(text))])
    Failed(reason:) -> json.object([#("reason", json.string(reason))])
    Cancelled -> json.object([])
  }
}

fn event_decoder(kind) {
  case kind {
    "started" -> {
      use box_id <- decode.field("box_id", decode.string)
      use provider <- decode.field("provider", decode.string)
      use model <- decode.field("model", decode.string)
      use policy <- decode.field("policy", decode.string)
      decode.success(Started(box_id:, provider:, model:, policy:))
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
      use text <- decode.field("text", decode.string)
      decode.success(Returned(call:, text:))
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
