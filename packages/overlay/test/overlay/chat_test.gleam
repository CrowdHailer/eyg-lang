import gleam/dict
import gleam/int
import gleam/string
import overlay/agent
import overlay/chat
import overlay/llm/provider
import overlay/llm/provider/ollama
import overlay/llm/tool

// TODO move llm/chat -> llm and keep chat as an interaction patten
import overlay/llm/chat as completion

pub fn prompt_in_turn_test() {
  let state = new_chat()
  let counter = int.random(1000)
  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Say Penguin", counter)
  let assert [agent.CompleteAfter(ref:, thread:)] = actions
  assert [completion.UserMessage("Say Penguin", [])] == thread

  let response = completion.Completion("", "Penguin", [])
  let #(state, counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  assert [] == actions

  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Say Banana", counter)
  let assert [agent.CompleteAfter(ref:, thread:)] = actions
  assert [
      completion.UserMessage("Say Penguin", []),
      completion.AssistantMessage("", "Penguin", []),
      completion.UserMessage("Say Banana", []),
    ]
    == thread

  let response = completion.Completion("", "Banana", [])
  let #(_state, _counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  assert [] == actions
}

pub fn talk_and_steer_test() {
  let state = new_chat()
  let counter = int.random(1000)
  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Say hi", counter)
  let assert [agent.CompleteAfter(ref:, thread:)] = actions
  assert [completion.UserMessage("Say hi", [])] == thread

  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Say something else", counter)
  // No actions as the message is in the steering queue
  assert [] == actions
  let response = completion.Completion("", "Hello there", [])
  let #(_state, _counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  let assert [agent.CompleteAfter(ref: _, thread:)] = actions
  assert [
      completion.UserMessage("Say hi", []),
      completion.AssistantMessage("", "Hello there", []),
      completion.UserMessage("Say something else", []),
    ]
    == thread
}

pub fn tool_call_test() {
  let state = new_chat()
  let counter = int.random(1000)
  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "What is the time", counter)
  let assert [agent.CompleteAfter(ref:, thread:)] = actions
  assert [completion.UserMessage("What is the time", [])] == thread

  let call = agent.run_code("call1", "perform Now({})")
  let response = completion.Completion("", "", [call])
  let #(state, counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  let assert [agent.ProcessToolCall(ref, "call1", "perform Now({})")] = actions

  let #(_state, _counter, actions) =
    chat.from_evaluation(state, ref, "12:30", counter)
  let assert [agent.CompleteAfter(ref: _, thread: _)] = actions
}

pub fn parallel_tool_calls_test() {
  let state = new_chat()
  let counter = int.random(1000)
  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Add and subtract", counter)
  let assert [agent.CompleteAfter(ref:, thread: _)] = actions
  let add = agent.run_code("add", "!int_add(1, 2)")
  let subtract = agent.run_code("subtract", "!int_subtract(1, 2)")
  let response = completion.Completion("", "", [add, subtract])
  let #(state, counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  let assert [
    agent.ProcessToolCall(first, "add", "!int_add(1, 2)"),
    agent.ProcessToolCall(second, "subtract", "!int_subtract(1, 2)"),
  ] = actions
  assert first != second

  // Results return in any order, the model sees them in call order.
  let #(state, counter, actions) =
    chat.from_evaluation(state, second, "-1", counter)
  assert [] == actions
  let #(_state, _counter, actions) =
    chat.from_evaluation(state, first, "3", counter)
  let assert [agent.CompleteAfter(ref: _, thread:)] = actions
  assert [
      completion.UserMessage("Add and subtract", []),
      completion.AssistantMessage("", "", [add, subtract]),
      completion.ToolResultMessage("add", "3", []),
      completion.ToolResultMessage("subtract", "-1", []),
    ]
    == thread
}

pub fn finished_results_keep_both_ends_even_when_interrupted_test() {
  let state = chat.Chat(..new_chat(), tool_result_limit: 5)
  let assert Ok(#(state, counter, [agent.CompleteAfter(ref:, ..)])) =
    chat.prompt(state, "Read files", 0)
  let calls = [agent.run_code("a", "1"), agent.run_code("b", "2")]
  let response = completion.Completion("", "", calls)
  let assert #(
    state,
    counter,
    [agent.ProcessToolCall(first, ..), agent.ProcessToolCall(second, ..)],
  ) = chat.from_llm(state, #(ref, Ok(response)), counter)
  let assert #(state, counter, []) =
    chat.from_evaluation(state, first, "ab123xyz", counter)

  let assert [_, completion.ToolResultMessage("a", partial, _), ..] =
    chat.abort(state).history
  let assert #(_, _, [agent.CompleteAfter(thread:, ..)]) =
    chat.from_evaluation(state, second, "12345", counter)
  let assert [
    _,
    _,
    completion.ToolResultMessage("a", text, _),
    completion.ToolResultMessage("b", "12345", _),
  ] = thread
  assert partial == text
  assert string.starts_with(text, "ab\n\n[")
  assert string.contains(text, "3 characters omitted")
  assert string.ends_with(text, "]\n\nxyz")
}

pub fn invalid_and_valid_tool_calls_test() {
  let state = new_chat()
  let counter = int.random(1000)
  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Search and add", counter)
  let assert [agent.CompleteAfter(ref:, thread: _)] = actions
  let search = tool.Call("s1", tool.FunctionCall("search", dict.new()))
  let add = agent.run_code("add", "!int_add(1, 2)")
  let response = completion.Completion("", "", [search, add])
  let #(state, counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  let assert [agent.ProcessToolCall(ref, "add", "!int_add(1, 2)")] = actions
  let #(_state, _counter, actions) =
    chat.from_evaluation(state, ref, "3", counter)
  let assert [agent.CompleteAfter(ref: _, thread:)] = actions
  let assert [
    _,
    _,
    completion.ToolResultMessage("s1", err, []),
    completion.ToolResultMessage("add", "3", []),
  ] = thread
  assert string.contains(err, "Failed")
}

pub fn only_invalid_tool_calls_test() {
  let state = new_chat()
  let counter = int.random(1000)
  let assert Ok(#(state, counter, actions)) =
    chat.prompt(state, "Search", counter)
  let assert [agent.CompleteAfter(ref:, thread: _)] = actions
  let search = tool.Call("s1", tool.FunctionCall("search", dict.new()))
  let response = completion.Completion("", "", [search])
  let #(_state, _counter, actions) =
    chat.from_llm(state, #(ref, Ok(response)), counter)
  let assert [agent.CompleteAfter(ref: _, thread:)] = actions
  let assert [_, _, completion.ToolResultMessage("s1", err, [])] = thread
  assert string.contains(err, "Failed")
}

fn new_chat() {
  chat.new(
    provider.Llm(provider.Ollama(ollama.local()), ""),
    provider.Context("", []),
  )
}
