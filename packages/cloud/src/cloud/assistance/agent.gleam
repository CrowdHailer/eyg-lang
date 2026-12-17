//// The agent is the tool loop, sometimes called the inner loop.
//// The llm is asked to continue a chat, its completion is streamed and the code of each of its tool calls is run,
//// until it replies without calling a tool.
//// A chat, see `cloud/assistance/chat`, decides when to reply and keeps the messages.

import cloud/compute/box
import cloud/compute/terminal
import cloud/system/stream
import eyg/analysis/type_/binding/debug
import gleam/http/request
import gleam/list
import gleam/result
import gleam/string
import gleam/uri
import overlay/agent
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/stream as llm_stream
import overlay/llm/tool

/// What happens as the agent replies.
pub type Event {
  /// The completion streamed so far.
  Streamed(completion: chat.Completion(tool.Call))
  /// A message is added to the chat.
  Added(message: chat.Message(tool.Call))
}

/// Continue the chat until the llm replies without calling a tool.
/// `run` runs the code of a tool call, the calls of a completion run one after another.
/// Each event is given to `update` as it happens.
pub fn reply(
  llm: provider.Llm,
  context: provider.Context,
  history: chat.History,
  run: fn(String) -> Result(String, String),
  update: fn(Event) -> Nil,
) -> Result(Nil, String) {
  use completion <- result.try(
    stream_completion(llm, context, history, fn(completion) {
      update(Streamed(completion))
    }),
  )
  let message = chat.from_completion(completion)
  update(Added(message))
  case completion.tool_calls {
    [] -> Ok(Nil)
    calls -> {
      let results =
        list.map(calls, fn(call) {
          let result = call_tool(call.function, run)
          let message =
            chat.ToolResultMessage(call.id, agent.tool_result_text(result), [])
          update(Added(message))
          message
        })
      let history = list.flatten([history, [message], results])
      reply(llm, context, history, run, update)
    }
  }
}

fn call_tool(function, run) {
  let tool.FunctionCall(name:, arguments:) = function
  case agent.cast_tool_call(name, arguments) {
    Ok(agent.Run(code)) ->
      case run(code) {
        Ok(text) | Error(text) -> text
      }
    Error(reason) -> agent.describe_failure(reason, name, arguments)
  }
}

/// Why code could not run in a terminal, as told to the llm.
pub fn describe(reason: terminal.Error) -> String {
  case reason {
    terminal.BoxError(reason) -> box.describe(reason)
    terminal.SyntaxError(reason) -> reason
    terminal.TypeErrors(errors) ->
      list.map(errors, fn(error) { debug.render_reason(error.1) })
      |> string.join("\n")
    reason -> string.inspect(reason)
  }
}

// The longest wait for the next part of a completion, an llm can think for a while.
const timeout = 300_000

/// Ask the llm to continue the chat, `partial` is given the completion so far as it arrives.
pub fn stream_completion(
  llm: provider.Llm,
  context: provider.Context,
  history: chat.History,
  partial: fn(chat.Completion(tool.Call)) -> Nil,
) -> Result(chat.Completion(tool.Call), String) {
  let request = provider.stream_completion_request(llm, context, history)
  let streamed = {
    use response <- result.try(stream.send(request, timeout))
    use streamed <- result.map(
      stream.fold(response, llm_stream.new(llm.provider), fn(s, chunk) {
        let s = llm_stream.push(s, chunk)
        partial(s.completion)
        s
      }),
    )
    streamed.completion
  }
  result.map_error(streamed, fn(reason) {
    case reason {
      stream.Status(status:, ..) ->
        case llm_stream.check_status(status) {
          Error(reason) -> reason
          Ok(Nil) -> stream.describe(reason)
        }
      _ ->
        "request to "
        <> uri.to_string(request.to_uri(request))
        <> " failed: "
        <> stream.describe(reason)
    }
  })
}
