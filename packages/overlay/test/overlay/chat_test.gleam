import gleam/dict
import overlay/agent
import overlay/chat
import overlay/llm/tool

// TODO move llm/chat -> llm and keep chat as an interaction patten
import overlay/llm/chat as completion

pub fn prompt_in_turn_test() {
  let state = chat.new()
  let assert Ok(#(state, actions)) = chat.prompt(state, "Say Penguin")
  let assert [agent.CompleteAfter(thread:)] = actions
  assert [completion.UserMessage("Say Penguin", [])] == thread

  let response = completion.Completion("", "Penguin", [])
  let #(state, actions) = chat.from_llm(state, Ok(response))
  assert [] == actions

  let assert Ok(#(state, actions)) = chat.prompt(state, "Say Banana")
  let assert [agent.CompleteAfter(thread:)] = actions
  assert [
      completion.UserMessage("Say Penguin", []),
      completion.AssistantMessage("", "Penguin", []),
      completion.UserMessage("Say Banana", []),
    ]
    == thread

  let response = completion.Completion("", "Banana", [])
  let #(_state, actions) = chat.from_llm(state, Ok(response))
  assert [] == actions
}

pub fn talk_and_steer_test() {
  let state = chat.new()
  let assert Ok(#(state, actions)) = chat.prompt(state, "Say hi")
  let assert [agent.CompleteAfter(thread:)] = actions
  assert [completion.UserMessage("Say hi", [])] == thread

  let assert Ok(#(state, actions)) = chat.prompt(state, "Say something else")
  // No actions as the message is in the steering queue
  assert [] == actions
  let response = completion.Completion("", "Hello there", [])
  let #(_state, actions) = chat.from_llm(state, Ok(response))
  let assert [agent.CompleteAfter(thread:)] = actions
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
  let assert [agent.CompleteAfter(thread:)] = actions
  assert [completion.UserMessage("What is the time", [])] == thread

  let call = agent.run_code("call1", "perform Now({})")
  let response = completion.Completion("", "", [call])
  let #(state, actions) = chat.from_llm(state, Ok(response))
  assert [agent.ExecuteCode("call1", "perform Now({})")] == actions

  let #(_state, actions) = chat.from_evaluation(state, 122, "12:30")
  echo actions
  todo
  // let assert Ok(#(state, actions)) = chat.prompt(state, "Say Banana")
  // let assert [agent.CompleteAfter(thread:)] = actions
  // assert [
  //     completion.UserMessage("Say Banana", []),
  //     completion.AssistantMessage("", "Penguin", []),
  //     completion.UserMessage("Say Banana", []),
  //   ]
  //   == thread

  // let response = completion.Completion("", "Banana", [])
  // let #(_state, actions) = chat.from_llm(state, Ok(response))
  // assert [] == actions
}
