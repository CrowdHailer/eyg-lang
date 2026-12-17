//// Offline model with one tool. The Bun transport retains the returned
//// session per thread. No database, API token or terminal is required.

import gleam/dict
import gleam/list
import oas/generator/utils
import overlay/ag_ui
import overlay/llm/chat
import overlay/llm/tool

pub fn respond(session, input, emit) {
  ag_ui.run(
    session,
    input,
    fn(history) {
      case list.last(history) {
        Ok(chat.UserMessage(prompt, _)) -> {
          let args = dict.from_list([#("text", utils.String(prompt))])
          let call = tool.Call("echo", tool.FunctionCall("echo", args))
          Ok(chat.Completion("", "", [call]))
        }
        Ok(chat.ToolResultMessage(_, text, _)) ->
          Ok(chat.Completion("", "Echo: " <> text, []))
        _ -> Error("Expected a prompt or echo result")
      }
    },
    fn(call) {
      let assert Ok(utils.String(text)) =
        dict.get(call.function.arguments, "text")
      tool.Return(text, [])
    },
    emit,
  )
}
