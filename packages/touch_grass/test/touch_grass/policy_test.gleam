import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/value as v
import gleam/option.{Some}
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/source

fn run(action, finish) {
  let rules =
    policy.match_rules(computer.effects(), [
      #("StandardOut", policy.PolicyField("out")),
      #("Env", policy.PolicyField("env")),
    ])
  let assert evaluation.Done(Ok(gates)) =
    policy.prepare(
      "{out: (s) -> { Pass(!string_append(s, \"!\")) },
        env: (_) -> { Mock(Some(\"ok\")) }}",
      source.Inline,
      rules,
    )
  let code = "let loop = !fix((self, n) -> {
    match !int_compare(n, 0) {
      Eq(_) -> { " <> finish <> " }
      | (_) -> {
        let _ = " <> action <> "
        self(!int_subtract(n, 1))
      }
    }
  })
  loop(10000)"
  let assert Ok(node) = source.parse(code, source.Inline)
  block.execute(node, [])
  |> evaluation.await
  |> policy.apply_policy(gates, "/")
  |> drain(0)
}

fn drain(step, count) {
  case step {
    evaluation.Done(result) -> #(result, count)
    evaluation.Conclude(#(reason, _, _, _), resume) -> {
      assert reason == break.UnhandledEffect("StandardOut", v.String("ok!"))
      drain(resume(Ok(v.unit())), count + 1)
    }
  }
}

pub fn long_sequence_of_passed_effects_transforms_each_output_once_test() {
  let assert #(Ok(#(Some(v.Integer(42)), _)), 10_000) =
    run("perform StandardOut(\"ok\")", "42")
}

pub fn consecutive_mocks_finish_without_calling_the_host_test() {
  let assert #(Ok(#(Some(v.Integer(42)), _)), 0) =
    run("perform Env(\"x\")", "42")
}

pub fn alternating_mocks_and_passes_preserve_the_final_error_test() {
  let assert #(Error(#(reason, _, _, _)), 10_000) =
    run(
      "match perform Env(\"x\") {
        Some(text) -> { perform StandardOut(text) }
        None(_) -> { perform StandardOut(\"unexpected\") }
      }",
      "perform Missing({})",
    )
  assert reason == break.UnhandledEffect("Missing", v.unit())
}
