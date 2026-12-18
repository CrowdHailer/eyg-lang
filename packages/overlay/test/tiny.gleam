import argv
import gleam/io
import gleam/list
import gleam/string
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm

pub fn main() {
  let prompt = string.join(argv.load().arguments, " ")
  let assert Ok(#(state, actions)) = chat.prompt(chat.new(), prompt)
  let state = perform(state, actions)
  let assert [answer, ..] = state.history
  io.println(llm.text(answer))
}

/// Perform each action and pass the reply back to the chat.
fn perform(state, actions) {
  case actions {
    [] -> state
    [agent.CompleteAfter(ref:, thread:), ..rest] -> {
      let #(state, next) = chat.from_llm(state, ref, Ok(model(thread)))
      perform(state, list.append(rest, next))
    }
    [agent.ExecuteCode(ref:, source:), ..rest] -> {
      // A real host evaluates the EYG source under its policy.
      let #(state, next) = chat.from_evaluation(state, ref, source)
      perform(state, list.append(rest, next))
    }
  }
}

/// An offline model that runs the prompt as code, then reports the result.
fn model(thread) {
  case list.last(thread) {
    Ok(llm.ToolResultMessage(text:, ..)) ->
      llm.Completion("", "Echo: " <> text, [])
    _ -> {
      let assert Ok(llm.UserMessage(text:, ..)) = list.last(thread)
      llm.Completion("", "", [agent.run_code("echo", text)])
    }
  }
}
