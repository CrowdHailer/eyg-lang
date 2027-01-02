import eyg/analysis/inference/levels_j/contextual as infer
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/value as v
import gleam/list
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/role
import touch_grass/source

fn rules() {
  policy.match_rules(computer.effects(), [#("Env", policy.PolicyField("env"))])
}

fn check(code) {
  let assert Ok(node) = source.parse(code, source.Inline)
  let assert infer.Done(analysis) =
    infer.pure()
    |> infer.with_expected_type(role.type_(rules()))
    |> infer.check(node)
  #(node, infer.all_errors(analysis))
}

pub fn a_role_has_a_colour_and_a_policy_to_start_test() {
  let assert #(node, []) =
    check(
      "{colour: Green({}), policy: (_) -> { {env: (_) -> { Mock(None({})) }} }}",
    )
  let assert Ok(value) = expression.execute(node, [])
  let assert Ok(#(role.Green, start)) = role.decode(value)
  let assert Ok(value) = expression.call(start, [#(v.unit(), node.1)])
  let assert Ok(gates) = policy.decode_policy(rules(), value)
  let assert evaluation.Done(policy.Resume(result)) =
    policy.decide(gates, "Env", v.String("HOME"), node.1)
  assert result == v.Tagged("None", v.unit())
}

pub fn a_policy_can_read_the_environment_when_started_test() {
  let assert #(_, []) =
    check(
      "{colour: Green({}), policy: (_) -> {
        let home = perform Env(\"HOME\")
        {env: (_) -> { Mock(home) }}
      }}",
    )
}

pub fn roles_require_a_known_colour_and_complete_pure_gates_test() {
  use code <- list.each([
    "{colour: Unknown({}), policy: (_) -> { {env: Pass} }}",
    "{colour: Green({}), policy: {env: Pass}}",
    "{colour: Green({}), policy: (_) -> { {} }}",
    "{colour: Green({}), policy: (_) -> { {env: (_) -> { Mock(1) }} }}",
    "{colour: Green({}), policy: (_) -> { {env: (key) -> { Mock(perform Env(key)) }} }}",
    "{colour: Green({}), policy: (_) -> { let _ = perform CWD({}) {env: Pass} }}",
  ])
  let #(_, errors) = check(code)
  assert errors != []
}
