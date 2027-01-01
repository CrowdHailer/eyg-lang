import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/cast
import gleam/list
import gleam/string
import ogre/origin
import overlay/agent
import touch_grass/interface

pub fn describe_effect_test() {
  let now =
    interface.Interface(
      name: "Now",
      lift_type: t.unit,
      lower_type: t.Integer,
      decode: cast.as_unit(_, Nil),
    )
  assert agent.describe_effect(now) == "Now(↑{} ↓Integer)"
}

pub fn system_prompt_lists_effects_test() {
  let prompt = agent.system_prompt(origin.https("eyg.run"), [effect("Now")])
  assert string.contains(prompt, "\nNow(↑{} ↓Integer)\n")
  assert string.contains(prompt, "https://eyg.run/llms.txt")
}

fn effect(name) {
  interface.Interface(
    name:,
    lift_type: t.unit,
    lower_type: t.Integer,
    decode: cast.as_unit(_, Nil),
  )
}

pub fn system_prompt_has_examples_for_available_effects_test() {
  let prompt = fn(names) {
    agent.system_prompt(origin.https("eyg.run"), list.map(names, effect))
  }
  let offline = prompt(["ReadFile", "WriteFile", "StandardError", "Exit"])
  assert string.contains(offline, "perform ReadFile")
  assert string.contains(offline, "perform WriteFile")
  assert !string.contains(offline, "perform Fetch")
  let browser = prompt(["Fetch", "DecodeJSON"])
  assert !string.contains(browser, "perform ReadFile")
  assert !string.contains(browser, "perform WriteFile")
  assert string.contains(browser, "perform Fetch")
}

pub fn system_prompt_separates_tool_from_source_test() {
  let prompt = agent.system_prompt(origin.https("eyg.run"), [])
  assert string.contains(prompt, "Never call run inside EYG")
}
