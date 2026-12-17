import gleam/dict
import gleam/option.{Some}
import oas/generator/utils
import ogre/origin
import overlay/llm/chat
import overlay/llm/tool
import overlay/session
import overlay/web/context
import overlay/web/state

fn config() -> state.Config {
  state.Config(origin: origin.https("eyg.test"), context: context.Default)
}

pub fn state() {
  let assert #(agent, Some(session.Fetch(id))) =
    session.update(
      session.new(),
      session.Prompt("Hello\n\n1. one\n2. three"),
      0,
    )
  let completion =
    chat.Completion("", "I’ll check the sum by running a script.", [
      run_code("abc", "!int_add(1, 2)"),
    ])
  let assert #(agent, Some(session.Execute(key, _))) =
    session.update(agent, session.Completed(id, Ok(completion)), 1)
  let assert #(agent, Some(session.Fetch(next))) =
    session.update(agent, session.Returned(key, tool.Return("3", [])), 2)
  let #(agent, _) =
    session.update(
      agent,
      session.Completed(next, Ok(chat.Completion("", "The sum is 3.", []))),
      3,
    )
  state.State(..state.new(config()), agent:)
}

fn run_code(id, code) {
  tool.Call(
    id:,
    function: tool.FunctionCall(
      name: "run",
      arguments: dict.from_list([
        #("code", utils.String(code)),
      ]),
    ),
  )
}
