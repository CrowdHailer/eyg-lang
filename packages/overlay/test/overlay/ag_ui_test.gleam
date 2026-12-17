import ag_ui_demo
import overlay/llm/chat
import overlay/session

pub fn thread_test() {
  let input =
    "{\"threadId\":\"a\",\"runId\":\"b\",\"messages\":[{\"role\":\"user\",\"content\":\"hello\"}]}"
  let assert Ok(agent) = ag_ui_demo.respond(session.new(), input, fn(_) { Nil })
  let assert [
    chat.UserMessage("hello", _),
    _,
    chat.ToolResultMessage(_, "hello", _),
    chat.AssistantMessage("", "Echo: hello", []),
  ] = session.history(agent)
  assert session.state(agent) == session.Idle
  let assert Error(_) = ag_ui_demo.respond(agent, "{}", fn(_) { Nil })
}
