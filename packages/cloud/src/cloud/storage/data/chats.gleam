//// The events of a chat with an llm about a box, they are enough to continue the chat,
//// see `cloud/assistance/chat`.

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
        Error(_) -> decode.failure(Retried, "chat event " <> kind)
      }
    })
    decode.success(#(seq, event))
  })
}

/// A chat's events, they are recorded with the events of the organisation.
/// They are what was given to Overlay's chat, see `overlay/chat`,
/// so the chat is the same when they are given again.
pub type Event {
  /// A chat is with a model of one of the organisation's providers about a box, messages are sent after it starts.
  /// The code of the llm's tool calls runs with the box's policy named `policy`.
  Started(box_id: String, provider: String, model: String, policy: String)
  /// A message was sent, it steers a chat that is replying.
  Prompted(message: String)
  /// A message was sent to follow up once the chat would otherwise stop.
  FollowedUp(message: String)
  /// The completion asked for with the ref, or why it could not be made.
  Thought(ref: Int, result: Result(chat.Completion(tool.Call), String))
  /// What the code of the tool call with the ref returned, or why it failed, as told to the llm.
  Processed(ref: Int, text: String)
  /// The reply was stopped and why, the code running for it is halted.
  Stopped(reason: String)
  /// The request of a reply that failed was made again.
  Retried
}

pub fn event_kind(event: Event) -> String {
  case event {
    Started(..) -> "started"
    Prompted(..) -> "prompted"
    FollowedUp(..) -> "followed_up"
    Thought(..) -> "thought"
    Processed(..) -> "processed"
    Stopped(..) -> "stopped"
    Retried -> "retried"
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
    Prompted(message:) | FollowedUp(message:) ->
      json.object([#("message", json.string(message))])
    Thought(ref:, result: Ok(completion)) ->
      json.object([
        #("ref", json.int(ref)),
        #("completion", completion_to_json(completion)),
      ])
    Thought(ref:, result: Error(reason)) ->
      json.object([#("ref", json.int(ref)), #("reason", json.string(reason))])
    Processed(ref:, text:) ->
      json.object([#("ref", json.int(ref)), #("text", json.string(text))])
    Stopped(reason:) -> json.object([#("reason", json.string(reason))])
    Retried -> json.object([])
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
    "prompted" -> {
      use message <- decode.field("message", decode.string)
      decode.success(Prompted(message:))
    }
    "followed_up" -> {
      use message <- decode.field("message", decode.string)
      decode.success(FollowedUp(message:))
    }
    "thought" -> {
      use ref <- decode.field("ref", decode.int)
      use result <- decode.then(
        decode.one_of(
          decode.field("completion", completion_decoder(), fn(completion) {
            decode.success(Ok(completion))
          }),
          [
            decode.field("reason", decode.string, fn(reason) {
              decode.success(Error(reason))
            }),
          ],
        ),
      )
      decode.success(Thought(ref:, result:))
    }
    "processed" -> {
      use ref <- decode.field("ref", decode.int)
      use text <- decode.field("text", decode.string)
      decode.success(Processed(ref:, text:))
    }
    "stopped" -> {
      use reason <- decode.field("reason", decode.string)
      decode.success(Stopped(reason:))
    }
    "retried" -> decode.success(Retried)
    _ -> decode.failure(Retried, "chat event kind")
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
