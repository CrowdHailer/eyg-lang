import argv
import gleam/io
import gleam/option.{None, Some}
import gleam/string
import overlay/langfuse
import overlay/llm/chat
import overlay/session as agent

pub fn main() {
  let prompt = string.join(argv.load().arguments, " ")
  let assert #(session, Some(agent.Fetch(id))) =
    agent.update(agent.new(), agent.Prompt(prompt), langfuse.now())

  // An offline model that echoes the user.
  let assert [chat.UserMessage(text, _)] = agent.history(session)
  let reply = chat.Completion("", "Echo: " <> text, [])
  let assert #(session, None) =
    agent.update(session, agent.Completed(id, Ok(reply)), langfuse.now())

  let assert [_, answer] = agent.history(session)
  io.println(chat.text(answer))
}
