import gleam/dict
import gleam/string
import overlay/agent
import overlay/chat
import overlay/llm/tool

// TODO move llm/chat -> llm and keep chat as an interaction patten
import overlay/llm/chat as completion

/// Reply to the request of the current turn.
fn reply(state: chat.Chat, result) {
  let assert chat.Running(run:, ..) = state.status
  chat.from_llm(state, run.turn.position, result)
}

pub fn prompt_in_turn_test() {
  let state = chat.new()
  let assert Ok(#(state, actions)) = chat.prompt(state, "Say Penguin")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [completion.UserMessage("Say Penguin", [])] == thread

  let response = completion.Completion("", "Penguin", [])
  let #(state, actions) = reply(state, Ok(response))
  assert [] == actions

  let assert Ok(#(state, actions)) = chat.prompt(state, "Say Banana")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("Say Penguin", []),
      completion.AssistantMessage("", "Penguin", []),
      completion.UserMessage("Say Banana", []),
    ]
    == thread

  let response = completion.Completion("", "Banana", [])
  let #(_state, actions) = reply(state, Ok(response))
  assert [] == actions
}

pub fn talk_and_steer_test() {
  let state = chat.new()
  let assert Ok(#(state, actions)) = chat.prompt(state, "Say hi")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [completion.UserMessage("Say hi", [])] == thread

  let assert Ok(#(state, actions)) = chat.prompt(state, "Say something else")
  // No actions as the message is in the steering queue
  assert [] == actions
  let response = completion.Completion("", "Hello there", [])
  let #(_state, actions) = reply(state, Ok(response))
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("Say hi", []),
      completion.AssistantMessage("", "Hello there", []),
      completion.UserMessage("Say something else", []),
    ]
    == thread
}

pub fn tool_call_test() {
  let state = chat.new()
  let assert Ok(#(state, actions)) = chat.prompt(state, "What is the time")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [completion.UserMessage("What is the time", [])] == thread

  let call = agent.run_code("call1", "perform Now({})")
  let response = completion.Completion("", "", [call])
  let #(state, actions) = reply(state, Ok(response))
  let assert [agent.ExecuteCode(ref, "perform Now({})")] = actions

  let #(state, actions) = chat.from_evaluation(state, ref, "12:30")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("What is the time", []),
      completion.AssistantMessage("", "", [call]),
      completion.ToolResultMessage("call1", "12:30", []),
    ]
    == thread

  let response = completion.Completion("", "It is 12:30", [])
  let #(state, actions) = reply(state, Ok(response))
  assert [] == actions
  assert chat.Ready == state.status
  assert [
      completion.AssistantMessage("", "It is 12:30", []),
      completion.ToolResultMessage("call1", "12:30", []),
      completion.AssistantMessage("", "", [call]),
      completion.UserMessage("What is the time", []),
    ]
    == state.history
}

pub fn parallel_tool_calls_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Add and subtract")
  let add = agent.run_code("add", "!int_add(1, 2)")
  let subtract = agent.run_code("subtract", "!int_subtract(1, 2)")
  let response = completion.Completion("", "", [add, subtract])
  let #(state, actions) = reply(state, Ok(response))
  let assert [
    agent.ExecuteCode(first, "!int_add(1, 2)"),
    agent.ExecuteCode(second, "!int_subtract(1, 2)"),
  ] = actions
  assert first != second

  // Results return in any order, the model sees them in call order.
  let #(state, actions) = chat.from_evaluation(state, second, "-1")
  assert [] == actions
  let #(_state, actions) = chat.from_evaluation(state, first, "3")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("Add and subtract", []),
      completion.AssistantMessage("", "", [add, subtract]),
      completion.ToolResultMessage("add", "3", []),
      completion.ToolResultMessage("subtract", "-1", []),
    ]
    == thread
}

pub fn invalid_tool_call_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Search")
  let search = tool.Call("s1", tool.FunctionCall("search", dict.new()))
  let response = completion.Completion("", "", [search])
  let #(_state, actions) = reply(state, Ok(response))
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  let assert [
    _,
    _,
    completion.ToolResultMessage(
      "s1",
      "Failed to call tool `search` it is not setup.",
      [],
    ),
  ] = thread
}

pub fn invalid_and_valid_tool_calls_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Search and add")
  let search = tool.Call("s1", tool.FunctionCall("search", dict.new()))
  let add = agent.run_code("add", "!int_add(1, 2)")
  let response = completion.Completion("", "", [search, add])
  let #(state, actions) = reply(state, Ok(response))
  let assert [agent.ExecuteCode(ref, "!int_add(1, 2)")] = actions
  let #(_state, actions) = chat.from_evaluation(state, ref, "3")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  let assert [
    _,
    _,
    completion.ToolResultMessage("s1", _, []),
    completion.ToolResultMessage("add", "3", []),
  ] = thread
}

pub fn unexpected_replies_are_ignored_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "What is the time")
  // No tool is running.
  assert #(state, []) == chat.from_evaluation(state, 1, "12:30")

  let call = agent.run_code("call1", "perform Now({})")
  let response = completion.Completion("", "", [call])
  let #(state, actions) = reply(state, Ok(response))
  let assert [agent.ExecuteCode(ref, _)] = actions
  // A tool is running, not the model.
  assert #(state, []) == reply(state, Ok(response))
  // No tool has this reference.
  assert #(state, []) == chat.from_evaluation(state, ref + 1, "12:30")

  let #(state, actions) = chat.from_evaluation(state, ref, "12:30")
  let assert [agent.CompleteAfter(..)] = actions
  // The result was already received.
  assert #(state, []) == chat.from_evaluation(state, ref, "12:30")
}

pub fn steer_while_tools_run_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "What is the time")
  let call = agent.run_code("call1", "perform Now({})")
  let response = completion.Completion("", "", [call])
  let #(state, actions) = reply(state, Ok(response))
  let assert [agent.ExecuteCode(ref, _)] = actions

  let assert Ok(#(state, actions)) = chat.prompt(state, "In Paris")
  assert [] == actions
  // Steering is delivered with the results, once the whole batch finishes.
  let #(_state, actions) = chat.from_evaluation(state, ref, "12:30")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("What is the time", []),
      completion.AssistantMessage("", "", [call]),
      completion.ToolResultMessage("call1", "12:30", []),
      completion.UserMessage("In Paris", []),
    ]
    == thread
}

pub fn follow_up_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Say hi")
  let assert Ok(#(state, actions)) = chat.follow_up(state, "Say bye")
  assert [] == actions
  let assert Ok(#(state, actions)) = chat.prompt(state, "Be brief")
  assert [] == actions

  // Steering is delivered before the follow up.
  let #(state, actions) =
    reply(state, Ok(completion.Completion("", "Hello there", [])))
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  let assert [_, _, completion.UserMessage("Be brief", [])] = thread
  let #(state, actions) = reply(state, Ok(completion.Completion("", "Hi", [])))
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("Say hi", []),
      completion.AssistantMessage("", "Hello there", []),
      completion.UserMessage("Be brief", []),
      completion.AssistantMessage("", "Hi", []),
      completion.UserMessage("Say bye", []),
    ]
    == thread
  let #(state, actions) = reply(state, Ok(completion.Completion("", "Bye", [])))
  assert [] == actions
  assert chat.Ready == state.status
}

pub fn follow_up_when_ready_test() {
  let assert Ok(#(_state, actions)) = chat.follow_up(chat.new(), "Say hi")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [completion.UserMessage("Say hi", [])] == thread
}

pub fn retry_failed_completion_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Say hi")
  let #(state, actions) = reply(state, Error("rate limited"))
  assert [] == actions
  let assert chat.Failed(reason: "rate limited", ..) = state.status

  let #(state, actions) = chat.retry(state)
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [completion.UserMessage("Say hi", [])] == thread
  let #(state, _actions) =
    reply(state, Ok(completion.Completion("", "Hello", [])))
  assert chat.Ready == state.status
}

pub fn prompt_after_failure_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "What is the time")
  let call = agent.run_code("call1", "perform Now({})")
  let response = completion.Completion("", "", [call])
  let #(state, actions) = reply(state, Ok(response))
  let assert [agent.ExecuteCode(ref, _)] = actions
  let #(state, _actions) = chat.from_evaluation(state, ref, "12:30")
  let #(state, _actions) = reply(state, Error("offline"))

  // Turns that completed are kept, the failed request is not repeated.
  let assert Ok(#(_state, actions)) = chat.prompt(state, "Try again")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("What is the time", []),
      completion.AssistantMessage("", "", [call]),
      completion.ToolResultMessage("call1", "12:30", []),
      completion.UserMessage("Try again", []),
    ]
    == thread
}

pub fn abort_running_tools_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Add and wait")
  let add = agent.run_code("add", "!int_add(1, 2)")
  let wait = agent.run_code("wait", "perform Sleep(1000)")
  let response = completion.Completion("", "", [add, wait])
  let #(state, actions) = reply(state, Ok(response))
  let assert [agent.ExecuteCode(first, _), agent.ExecuteCode(second, _)] =
    actions
  let #(state, _actions) = chat.from_evaluation(state, first, "3")
  let assert Ok(#(state, _actions)) = chat.follow_up(state, "Then stop")

  let state = chat.abort(state)
  assert chat.Ready == state.status
  // A late result is ignored.
  assert #(state, []) == chat.from_evaluation(state, second, "{}")
  let assert Ok(#(_state, actions)) = chat.prompt(state, "Why stop?")
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  assert [
      completion.UserMessage("Add and wait", []),
      completion.AssistantMessage("", "", [add, wait]),
      completion.ToolResultMessage("add", "3", []),
      completion.ToolResultMessage("wait", "Interrupted; outcome unknown", []),
      completion.UserMessage("Why stop?", []),
    ]
    == thread
}

pub fn abort_while_thinking_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Say hi")
  let state = chat.abort(state)
  assert [completion.UserMessage("Say hi", [])] == state.history
}

pub fn completion_from_aborted_run_is_ignored_test() {
  let state = chat.new()
  let assert Ok(#(state, actions)) = chat.prompt(state, "Say hi")
  let assert [agent.CompleteAfter(ref:, ..)] = actions
  let state = chat.abort(state)
  let assert Ok(#(state, actions)) = chat.prompt(state, "Say bye")
  let assert [agent.CompleteAfter(ref: next, ..)] = actions
  assert ref != next
  // The reply to "Say hi" arrives late.
  let #(state, actions) =
    chat.from_llm(state, ref, Ok(completion.Completion("", "Hi", [])))
  assert [] == actions
  let assert chat.Running(..) = state.status
}

pub fn long_tool_result_is_bounded_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "Read the log")
  let call = agent.run_code("call1", "perform ReadFile(\"log\")")
  let #(state, actions) =
    reply(state, Ok(completion.Completion("", "", [call])))
  let assert [agent.ExecuteCode(ref, _)] = actions
  let log = string.repeat("a", 30_000)
  let #(_state, actions) = chat.from_evaluation(state, ref, log)
  let assert [agent.CompleteAfter(thread:, ..)] = actions
  let assert [_, _, completion.ToolResultMessage("call1", text, [])] = thread
  assert text == agent.tool_result_text(log)
  assert string.length(text) < 30_000
}

pub fn messages_and_queued_input_test() {
  let state = chat.new()
  let assert Ok(#(state, _actions)) = chat.prompt(state, "What is the time")
  assert [completion.UserMessage("What is the time", [])]
    == chat.messages(state)
  let call = agent.run_code("call1", "perform Now({})")
  let #(state, actions) =
    reply(state, Ok(completion.Completion("", "", [call])))
  let assert [agent.ExecuteCode(ref, _)] = actions
  let assert Ok(#(state, _actions)) = chat.prompt(state, "In Paris")
  let assert Ok(#(state, _actions)) = chat.follow_up(state, "Thanks")
  assert ["In Paris"] == chat.steering(state)
  assert ["Thanks"] == chat.follow_ups(state)
  assert [
      completion.AssistantMessage("", "", [call]),
      completion.UserMessage("What is the time", []),
    ]
    == chat.messages(state)

  let #(state, _actions) = chat.from_evaluation(state, ref, "12:30")
  assert [] == chat.steering(state)
  assert [
      completion.UserMessage("In Paris", []),
      completion.ToolResultMessage("call1", "12:30", []),
      completion.AssistantMessage("", "", [call]),
      completion.UserMessage("What is the time", []),
    ]
    == chat.messages(state)
}
