import gleam/json
import gleam/list
import overlay/agent
import overlay/history
import overlay/llm/chat

pub fn round_trip_test() {
  let messages = [
    chat.UserMessage("What is the time", ["image"]),
    chat.AssistantMessage("think", "Checking", [
      agent.run_code("call1", "perform Now({})"),
    ]),
    chat.ToolResultMessage("call1", "12:30", []),
  ]
  list.each(messages, fn(message) {
    let encoded = history.encode(message) |> json.to_string
    assert Ok(message) == json.parse(encoded, history.decoder())
  })
}

pub fn unknown_role_test() {
  let assert Error(_) = json.parse("{\"role\":\"system\"}", history.decoder())
}
