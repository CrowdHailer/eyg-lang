import cloud/beam/box_session
import cloud/compute/effects
import cloud/compute/platform
import cloud/compute/resources
import cloud/helpers
import cloud/storage/data/terminals
import envoy
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/value as v
import gleam/dict
import gleam/option.{Some}
import gleam/string
import simplifile
import touch_grass/policy
import touch_grass/screen
import touch_grass/source

pub fn named_box_permissions_are_opt_in_test() {
  let assert Ok(code) = simplifile.read("policy.eyg")
  let named = fn(code) {
    let assert Ok(node) = source.parse(code, source.Inline)
    let assert Ok(value) = expression.execute(node, [])
    let assert Ok(gates) =
      policy.decode_policy(effects.policy_for(value), value)
    gates
  }
  let reader = string.replace(code, "screen_input: pass,", "")
  let legacy = string.replace(reader, "screen_capture: pass,", "")
  assert !dict.has_key(named(legacy), "Screen")
  let gates = named(reader)
  let meta = source.Location(source.Inline, source.Json)
  let capture = v.Tagged("Capture", v.unit())
  let input = v.Tagged("Type", v.String("hello"))
  let assert evaluation.Done(policy.Perform(_, _)) =
    policy.decide(gates, "Screen", capture, meta)
  assert policy.decide(gates, "Screen", input, meta)
    == evaluation.Done(policy.Unavailable)
}

pub fn terminal_checks_permissions_and_input_before_pausing_test() {
  let scope = resources.new(helpers.context(), helpers.hub(), "test-box")
  let dispatch = fn(input) {
    let assert Ok(effect) =
      resources.dispatch(
        scope,
        "Screen",
        input,
        source.Location(source.Inline, source.Json),
      )
    effect
  }
  let check = fn(permission, input, reason) {
    let expected = case envoy.get(permission) {
      Ok("1") -> {
        let assert Ok(command) = screen.decode(input)
        platform.Wait(
          terminals.SessionCommand(Some(box_session.Screen(command))),
        )
      }
      _ -> platform.Resume(v.error(v.String(reason)))
    }
    assert dispatch(input) == expected
  }
  check(
    "EYG_SCREEN_CAPTURE",
    v.Tagged("Capture", v.unit()),
    "Screen capture denied",
  )
  check(
    "EYG_SCREEN_INPUT",
    v.Tagged("Type", v.String("test")),
    "Screen input denied",
  )
  let assert platform.Resume(v.Tagged("Error", v.String(_))) =
    dispatch(v.Tagged("Type", v.String("one\ntwo")))
  let assert platform.Resume(v.Tagged("Error", v.String(_))) =
    dispatch(v.Tagged("Press", v.String("Control+o")))
  let assert platform.Resume(v.Tagged("Error", v.String(_))) =
    dispatch(v.Tagged(
      "Click",
      v.Record(dict.from_list([#("x", v.Integer(1280)), #("y", v.Integer(1))])),
    ))
  Nil
}
