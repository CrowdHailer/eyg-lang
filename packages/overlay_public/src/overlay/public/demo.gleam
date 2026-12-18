import ogre/origin
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm
import overlay/web/context
import overlay/web/state

fn config() -> state.Config {
  state.Config(origin: origin.https("eyg.test"), context: context.Default)
}

/// A chat that has run one tool call and answered.
pub fn state() {
  let assert Ok(#(conversation, [agent.CompleteAfter(ref:, ..)])) =
    chat.prompt(chat.new(), "Hello\n\n1. one\n2. three")
  let completion =
    llm.Completion(
      "",
      "Thats a really long and interesting question I will start by looking into the details and running a script to access all the files",
      [agent.run_code("abc", "!int_add(1, 2)")],
    )
  let assert #(conversation, [agent.ExecuteCode(ref:, ..)]) =
    chat.from_llm(conversation, ref, Ok(completion))
  let assert #(conversation, [agent.CompleteAfter(ref:, ..)]) =
    chat.from_evaluation(conversation, ref, "3")
  let #(conversation, _) =
    chat.from_llm(
      conversation,
      ref,
      Ok(llm.Completion("", "The sum is 3.", [])),
    )
  state.State(..state.new(config()), chat: conversation)
}
