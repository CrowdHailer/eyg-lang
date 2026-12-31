//// The Cloud harness extends the portable computer interfaces.

import cloud/beam/browser_port
import cloud/box/browser
import eyg/interpreter/cast
import eyg/interpreter/value as v
import gleam/list
import gleam/result
import touch_grass
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/policy
import touch_grass/wasi_exec

pub type Effect {
  Computer(computer.Effect)
  WasiExec(wasi_exec.Input)
  Browser(browser.Command)
}

fn extensions() {
  [
    #(touch_grass.map(touch_grass.wasi_exec(), WasiExec), "wasi_exec"),
    #(touch_grass.map(browser.interface(), Browser), "browser"),
  ]
}

fn rules(extensions: List(#(interface.Interface(Effect, a), String))) {
  let common =
    list.map(computer.policy_spec(), fn(rule) {
      #(touch_grass.map(rule.0, Computer), rule.1)
    })
  list.append(
    list.map(extensions, fn(item) { #(item.0, policy.PolicyField(item.1)) }),
    common,
  )
}

pub fn policy_spec() -> List(#(interface.Interface(Effect, a), policy.Rule)) {
  rules(extensions())
}

/// Older box policies only expose capabilities they explicitly define.
pub fn policy_for(value) {
  extensions()
  |> list.filter(fn(extension) {
    result.is_ok(cast.field(extension.1, Ok, value))
  })
  |> rules
}

pub fn all() -> interface.Harness(Effect, meta) {
  list.map(policy_spec(), fn(rule) { rule.0 })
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
