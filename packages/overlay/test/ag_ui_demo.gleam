//// Offline model that runs the prompt as code and an executor that echoes
//// it. The Bun transport retains the returned chat per thread. No database,
//// API token or terminal is required.

import gleam/list
import overlay/ag_ui
import overlay/agent
import overlay/llm/chat

pub fn respond(chat, input) {
  ag_ui.run(
    chat,
    input,
    fn(history) {
      case list.last(history) {
        Ok(chat.UserMessage(prompt, _)) ->
          Ok(chat.Completion("", "", [agent.run_code("echo", prompt)]))
        Ok(chat.ToolResultMessage(_, text, _)) ->
          Ok(chat.Completion("", "Echo: " <> text, []))
        _ -> Error("Expected a prompt or echo result")
      }
    },
    fn(code) { code },
  )
}
