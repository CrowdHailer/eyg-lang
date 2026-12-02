//// Tool calls run as terminals. The code of each call is the only turn of a terminal made for it,
//// and the calls run at the same time. Their changes are merged into the box by the box's process,
//// a change that conflicts with another call's change is rejected and the call returns the rejection.
////
//// A chat's llm makes tool calls, and an agent outside the service can send them through the API.

import cloud/assistance/context.{type Context}
import cloud/compute
import cloud/compute/box
import cloud/compute/terminal
import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import overlay/agent
import overlay/llm/tool
import overlay/tools/run

/// What a tool call returned, the text the llm is told, and the terminal its code ran in if it ran.
pub type Returned {
  Returned(
    call: String,
    terminal: Option(String),
    result: Result(String, String),
  )
}

/// Run the calls in the box, `chat` is the chat whose llm made them.
/// A chat's call that already has a terminal is finished in it rather than run again.
/// Results are in the order of the calls.
pub fn run(
  context: Context,
  box: String,
  chat: Option(String),
  calls: List(tool.Call),
) -> List(Returned) {
  let reply = process.new_subject()
  list.each(calls, fn(call) {
    process.spawn(fn() {
      process.send(reply, #(call.id, one(context, box, chat, call)))
    })
  })
  let returned =
    list.map(calls, fn(_) {
      // A call can sleep or make slow requests.
      case process.receive(reply, 3_600_000) {
        Ok(returned) -> returned
        Error(Nil) -> #("", Returned("", None, Error("the call timed out")))
      }
    })
  list.map(calls, fn(call: tool.Call) {
    case list.key_find(returned, call.id) {
      Ok(returned) -> returned
      Error(Nil) -> Returned(call.id, None, Error("the call timed out"))
    }
  })
}

fn one(context: Context, box: String, chat: Option(String), call: tool.Call) {
  let tool.Call(id, tool.FunctionCall(name, arguments)) = call
  case agent.cast_tool_call(name, arguments) {
    Error(reason) ->
      Returned(id, None, Error(agent.describe_failure(reason, name, arguments)))
    Ok(agent.Run(code)) ->
      case
        compute.run_once(context.compute, box, terminal.Call(chat, id), code)
      {
        Ok(#(terminal, #(Ok(text), output))) ->
          Returned(id, Some(terminal.id), Ok(run.report(output, text)))
        Ok(#(terminal, #(Error(reason), output))) ->
          Returned(id, Some(terminal.id), Error(run.report(output, reason)))
        Error(reason) -> Returned(id, None, Error(describe(reason)))
      }
  }
}

fn describe(reason) {
  case reason {
    box.Missing -> "the box is missing"
    box.Taken -> "the box already exists"
    box.Conflict(paths) -> "File changes conflict\n" <> string.join(paths, "\n")
    box.Invalid(errors) ->
      "File changes rejected\n" <> string.join(errors, "\n")
    box.Failed(message) -> message
    box.Stopped -> "stopped before it finished"
    box.Outdated -> "changed since it was read"
  }
}
