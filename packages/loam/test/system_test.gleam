import gleam/int
import gleam/option.{None, Some}
import loam/sandbox
import loam/system

pub fn traverse_preserves_effect_and_result_order_test() {
  let workflow = {
    use value <- system.traverse([1, 2, 3])
    use Nil <- system.map(system.stdout(int.to_string(value)))
    value * 2
  }
  let assert #(sandbox.Returned(values), sandbox) =
    sandbox.run(workflow, sandbox.sandbox())
  assert values == [2, 4, 6]
  assert sandbox.stdout == ["3", "2", "1"]
}

pub fn explicit_spans_preserve_sandbox_effects_and_results_test() {
  let workflow =
    system.span(
      "workflow",
      [#("task", "test")],
      fn() {
        use Nil <- system.then(system.stdout("before"))
        use result <- system.then(
          system.span(
            "lookup",
            [],
            fn() { system.Done(Error("missing")) },
            fn(result) {
              case result {
                Ok(_) -> None
                Error(message) -> Some(message)
              }
            },
          ),
        )
        use Nil <- system.map(system.stdout("after"))
        result
      },
      fn(_) { None },
    )
  let assert #(sandbox.Returned(result), sandbox) =
    sandbox.run(workflow, sandbox.sandbox())
  assert result == Error("missing")
  assert sandbox.stdout == ["after", "before"]
}

pub fn exit_inside_explicit_span_preserves_status_test() {
  let workflow =
    system.span("exit", [], fn() { system.Exit(7) }, fn(_) { None })
  let assert #(sandbox.Exited(status), _) =
    sandbox.run(workflow, sandbox.sandbox())
  assert status == 7
}
