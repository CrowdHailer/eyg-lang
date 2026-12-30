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

pub fn a_role_binds_the_hosts_name_to_the_checked_gates_test() {
  let assert #(node, []) =
    check("{colour: Green({}), policy: {env: (_) -> { Mock(None({})) }}}")
  let assert Ok(value) = expression.execute(node, [])
  let assert Ok(role.Role("reader", role.Green, gates)) =
    role.decode("reader", value, rules())
  let assert evaluation.Done(policy.Resume(result)) =
    policy.decide(gates, "Env", v.String("HOME"), node.1)
  assert result == v.Tagged("None", v.unit())
}

pub fn roles_require_a_known_colour_and_complete_pure_gates_test() {
  use code <- list.each([
    "{colour: Unknown({}), policy: {env: Pass}}",
    "{colour: Green({}), policy: {}}",
    "{colour: Green({}), policy: {env: (_) -> { Mock(1) }}}",
    "{colour: Green({}), policy: {env: (key) -> { Mock(perform Env(key)) }}}",
  ])
  let #(_, errors) = check(code)
  assert errors != []
}
