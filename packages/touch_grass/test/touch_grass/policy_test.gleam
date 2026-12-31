import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/isomorphic as t
import eyg/interpreter/evaluation
import eyg/interpreter/value as v
import gleam/dict
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

fn rules() {
  let screen =
    interface.Interface(
      name: "Screen",
      lift_type: t.union([
        #("Capture", t.unit),
        #("Press", t.String),
        #("Type", t.String),
      ]),
      lower_type: t.String,
      decode: fn(_) { Ok(Nil) },
    )
  [#(screen, policy.ByVariant("Capture", "screen_capture", "screen_input"))]
}

fn prepare(code) {
  let assert evaluation.Done(Ok(gates)) =
    policy.prepare(code, source.Inline, rules())
  gates
}

fn decide(gates, input) {
  let assert evaluation.Done(action) =
    policy.decide(
      gates,
      "Screen",
      input,
      source.Location(source.Inline, source.Json),
    )
  action
}

pub fn omitted_gates_are_unavailable_test() {
  assert !dict.has_key(prepare("{}"), "Screen")
  let capture = v.Tagged("Capture", v.unit())
  let press = v.Tagged("Press", v.String("Enter"))
  let reader = prepare("{screen_capture: (x) -> { Pass(x) }}")
  let writer = prepare("{screen_input: (x) -> { Pass(x) }}")
  let assert policy.Perform(_, actual) = decide(reader, capture)
  assert actual == capture
  assert decide(reader, press) == policy.Unavailable
  let assert policy.Perform(_, actual) = decide(writer, press)
  assert actual == press
  assert decide(writer, capture) == policy.Unavailable
  assert decide(writer, v.unit()) == policy.Unavailable
}

pub fn variant_gates_can_mock_and_rewrite_within_their_group_test() {
  let gates =
    prepare(
      "{
    screen_capture: (_) -> { Mock(\"hidden\") },
    screen_input: (_) -> { Pass(Type(\"a\")) }
  }",
    )
  assert decide(gates, v.Tagged("Capture", v.unit()))
    == policy.Resume(v.String("hidden"))
  let assert policy.Perform(_, actual) =
    decide(gates, v.Tagged("Press", v.String("Enter")))
  assert actual == v.Tagged("Type", v.String("a"))
}

pub fn passing_cannot_switch_groups_test() {
  let gates =
    prepare(
      "{
    screen_capture: (_) -> { Pass(Press(\"Enter\")) },
    screen_input: (_) -> { Pass(Capture({})) }
  }",
    )
  assert decide(gates, v.Tagged("Capture", v.unit())) == policy.Unavailable
  assert decide(gates, v.Tagged("Press", v.String("Enter")))
    == policy.Unavailable
  let malformed = prepare("{screen_input: (_) -> { Pass({}) }}")
  assert decide(malformed, v.Tagged("Type", v.String("a")))
    == policy.Unavailable
}

pub fn both_gates_are_type_checked_test() {
  let errors = fn(code) {
    let assert Ok(node) = source.parse(code, source.Inline)
    let assert infer.Done(analysis) = policy.check(node, rules())
    infer.all_errors(analysis)
  }
  assert errors(
      "{screen_capture: (x) -> { Pass(x) }, screen_input: (_) -> { Mock(\"denied\") }}",
    )
    == []
  assert errors(
      "{screen_capture: (_) -> { Mock(1) }, screen_input: (x) -> { Pass(x) }}",
    )
    != []
  assert errors(
      "{screen_capture: (x) -> { Pass(x) }, screen_input: (_) -> { Mock(1) }}",
    )
    != []
}
