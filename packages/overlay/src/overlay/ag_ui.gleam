//// A small server-side AG-UI adapter. The caller owns one chat per thread
//// and supplies the model and code execution. Both are synchronous so the
//// events of a run are returned together, in order, for the transport to send.

import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/result
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm
import overlay/llm/tool

type Request {
  Request(thread: String, run: String, prompt: String)
}

fn request() {
  use thread <- decode.field("threadId", decode.string)
  use run <- decode.field("runId", decode.string)
  use messages <- decode.field("messages", decode.list(decode.dynamic))
  case list.last(messages) {
    Ok(last) -> {
      let user = {
        use role <- decode.field("role", decode.string)
        use prompt <- decode.field("content", decode.string)
        decode.success(#(role, prompt))
      }
      case decode.run(last, user) {
        Ok(#("user", prompt)) -> decode.success(Request(thread, run, prompt))
        _ -> invalid()
      }
    }
    _ -> invalid()
  }
}

fn invalid() {
  decode.failure(Request("", "", ""), "final text user message")
}

fn event(name, fields: List(#(String, String))) {
  json.object([
    #("type", json.string(name)),
    ..list.map(fields, fn(field) { #(field.0, json.string(field.1)) })
  ])
  |> json.to_string
}

/// Serve one RunAgentInput. Only the newest user message is added to the
/// server-owned history. Return the updated chat to its thread owner.
pub fn run(
  chat: chat.Chat,
  input: String,
  model: fn(llm.History) -> Result(llm.Completion(tool.Call), String),
  execute: fn(String) -> String,
) -> Result(#(chat.Chat, List(String)), String) {
  use req <- result.try(
    json.parse(input, request())
    |> result.replace_error(
      "Expected AG-UI RunAgentInput with a final text user message",
    ),
  )
  let ids = [#("threadId", req.thread), #("runId", req.run)]
  case chat.status {
    chat.Running(..) -> Error("Thread is busy")
    chat.Ready | chat.Failed(..) -> {
      let assert Ok(#(chat, actions)) = chat.prompt(chat, req.prompt)
        as "AG-UI content is not empty"
      let events = [event("RUN_STARTED", ids)]
      let #(chat, events) =
        drive(chat, actions, req.run, model, execute, events)
      let last = case chat.status {
        chat.Failed(reason:, ..) -> event("RUN_ERROR", [#("message", reason)])
        _ -> event("RUN_FINISHED", ids)
      }
      Ok(#(chat, list.reverse([last, ..events])))
    }
  }
}

/// Events are accumulated in reverse order.
fn drive(chat, actions, run, model, execute, events) {
  case actions {
    [] -> #(chat, events)
    [agent.CompleteAfter(ref:, thread:), ..rest] -> {
      let result = model(thread)
      let events = case result {
        Ok(llm.Completion(content: "", ..)) | Error(_) -> events
        Ok(llm.Completion(content:, ..)) -> {
          let ids = [#("messageId", run <> "-" <> int.to_string(ref))]
          [
            event("TEXT_MESSAGE_END", ids),
            event("TEXT_MESSAGE_CONTENT", [#("delta", content), ..ids]),
            event("TEXT_MESSAGE_START", [#("role", "assistant"), ..ids]),
            ..events
          ]
        }
      }
      let #(chat, next) = chat.from_llm(chat, ref, result)
      drive(chat, list.append(rest, next), run, model, execute, events)
    }
    [agent.ExecuteCode(ref:, source:), ..rest] -> {
      let id = run <> "-tool-" <> int.to_string(ref)
      let ids = [#("toolCallId", id)]
      let args = json.object([#("code", json.string(source))])
      let output = execute(source)
      let events = [
        event("TOOL_CALL_RESULT", [
          #("messageId", id <> "-result"),
          #("role", "tool"),
          #("content", output),
          ..ids
        ]),
        event("TOOL_CALL_END", ids),
        event("TOOL_CALL_ARGS", [#("delta", json.to_string(args)), ..ids]),
        event("TOOL_CALL_START", [#("toolCallName", "run"), ..ids]),
        ..events
      ]
      let #(chat, next) = chat.from_evaluation(chat, ref, output)
      drive(chat, list.append(rest, next), run, model, execute, events)
    }
  }
}
