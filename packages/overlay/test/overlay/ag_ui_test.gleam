import ag_ui_demo
import gleam/dynamic/decode
import gleam/json
import gleam/list
import overlay/ag_ui
import overlay/chat
import overlay/llm/chat as llm

fn input(content) {
  "{\"threadId\":\"a\",\"runId\":\"b\",\"messages\":[{\"role\":\"user\",\"content\":\""
  <> content
  <> "\"}]}"
}

fn types(events) {
  list.map(events, fn(event) {
    let assert Ok(name) = json.parse(event, decode.at(["type"], decode.string))
    name
  })
}

pub fn thread_test() {
  let assert Ok(#(state, events)) =
    ag_ui_demo.respond(chat.new(), input("hello"))
  assert chat.Ready == state.status
  let assert [
    llm.AssistantMessage("", "Echo: hello", []),
    llm.ToolResultMessage(_, "hello", _),
    _,
    llm.UserMessage("hello", _),
  ] = state.history
  assert [
      "RUN_STARTED", "TOOL_CALL_START", "TOOL_CALL_ARGS", "TOOL_CALL_END",
      "TOOL_CALL_RESULT", "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT",
      "TEXT_MESSAGE_END", "RUN_FINISHED",
    ]
    == types(events)

  // The next request continues the same thread.
  let assert Ok(#(state, _events)) = ag_ui_demo.respond(state, input("again"))
  assert 8 == list.length(state.history)
}

pub fn invalid_input_test() {
  let assert Error(_) = ag_ui_demo.respond(chat.new(), "{}")
}

pub fn model_error_test() {
  let model = fn(_history) { Error("offline") }
  let assert Ok(#(state, events)) =
    ag_ui.run(chat.new(), input("hi"), model, fn(code) { code })
  let assert chat.Failed(reason: "offline", ..) = state.status
  assert ["RUN_STARTED", "RUN_ERROR"] == types(events)

  // A failed thread accepts the next message.
  let assert Ok(#(state, _events)) = ag_ui_demo.respond(state, input("hello"))
  assert chat.Ready == state.status
}
