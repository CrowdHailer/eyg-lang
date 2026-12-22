//// Cloud supplies the Browser handler directly. The CLI installs it in EYG.

import cloud/beam/browser_port
import cloud/box/browser
import eyg/interpreter/state
import eyg/interpreter/value as v
import gleam/list
import gleam/result
import touch_grass
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy

pub type Effect {
  Computer(computer.Effect)
  Browser(browser.Command)
}

pub fn computer_policy_spec() -> List(
  #(interface.Interface(Effect, a), policy.Rule),
) {
  list.map(computer.policy_spec(), fn(rule) {
    #(touch_grass.map(rule.0, Computer), rule.1)
  })
}

/// Apply the host browser policy alongside the computer rules.
pub fn policy_spec() -> List(#(interface.Interface(Effect, a), policy.Rule)) {
  [
    #(
      touch_grass.map(browser.interface(), Browser),
      policy.PolicyField("browser"),
    ),
    ..computer_policy_spec()
  ]
}

pub fn all() -> interface.Harness(Effect, meta) {
  let common = list.map(computer.effects(), touch_grass.map(_, Computer))
  [touch_grass.map(browser.interface(), Browser), ..common]
}

pub fn cast(
  label: String,
  input: state.Value(meta),
) -> Result(Effect, state.Reason(meta)) {
  interface.cast(all(), label, input)
}

pub fn browse(
  command: browser.Command,
  send: browser_port.Send,
) -> browser.Value {
  browser.request(command)
  |> result.try(send)
  |> browser_result
}

pub fn browser_result(result: Result(browser.Value, String)) -> browser.Value {
  case result {
    Ok(v.Tagged("Ok", v.Record(_)) as answer)
    | Ok(v.Tagged("Error", v.String(_)) as answer) -> answer
    Ok(_) -> v.error(v.String("Invalid browser response"))
    Error(reason) -> v.error(v.String(reason))
  }
}
