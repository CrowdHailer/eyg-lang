//// A small server-side AG-UI adapter. The caller owns one session per
//// thread and supplies the model, tool handler and event transport.

import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import oas/generator/utils
import overlay/langfuse
import overlay/llm/chat
import overlay/llm/tool
import overlay/session as s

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

/// Serve one RunAgentInput. Only the newest user message is appended to the
/// server-owned history. Return the updated session to its thread owner.
pub fn run(
  session: s.Session,
  input: String,
  model: fn(chat.History) -> Result(chat.Completion(tool.Call), String),
  execute: fn(tool.Call) -> tool.Return,
  emit: fn(String) -> Nil,
) -> Result(s.Session, String) {
  use req <- result.try(
    json.parse(input, request())
    |> result.replace_error(
      "Expected AG-UI RunAgentInput with a final text user message",
    ),
  )
  let ids = [#("threadId", req.thread), #("runId", req.run)]
  case s.state(session) {
    s.Running(_) -> Error("Thread is busy")
    s.Idle -> {
      emit(event("RUN_STARTED", ids))
      let #(session, outcome) =
        drive(session, s.Prompt(req.prompt), req.run, model, execute, emit)
      case outcome {
        Ok(Nil) -> emit(event("RUN_FINISHED", ids))
        Error(reason) -> emit(event("RUN_ERROR", [#("message", reason)]))
      }
      Ok(session)
    }
  }
}

fn drive(session, message, run, model, execute, emit) {
  let #(session, action) = s.update(session, message, langfuse.now())
  case action {
    None -> #(session, Ok(Nil))
    Some(s.Fetch(id)) -> {
      let result = model(s.history(session))
      case result {
        Error(reason) -> #(
          s.update(session, s.Completed(id, result), langfuse.now()).0,
          Error(reason),
        )
        Ok(c) -> {
          let ids = [#("messageId", run <> "-" <> int.to_string(id))]
          case c.content {
            "" -> Nil
            text -> {
              emit(event("TEXT_MESSAGE_START", [#("role", "assistant"), ..ids]))
              emit(event("TEXT_MESSAGE_CONTENT", [#("delta", text), ..ids]))
              emit(event("TEXT_MESSAGE_END", ids))
            }
          }
          drive(session, s.Completed(id, result), run, model, execute, emit)
        }
      }
    }
    Some(s.Execute(key, call)) -> {
      let id = run <> "-tool-" <> int.to_string(key)
      let ids = [#("toolCallId", id)]
      emit(
        event("TOOL_CALL_START", [#("toolCallName", call.function.name), ..ids]),
      )
      let args = utils.fields_to_json(call.function.arguments) |> json.to_string
      emit(event("TOOL_CALL_ARGS", [#("delta", args), ..ids]))
      emit(event("TOOL_CALL_END", ids))
      let output: tool.Return = execute(call)
      emit(
        event("TOOL_CALL_RESULT", [
          #("messageId", id <> "-result"),
          #("role", "tool"),
          #("content", output.text),
          ..ids
        ]),
      )
      drive(session, s.Returned(key, output), run, model, execute, emit)
    }
  }
}
