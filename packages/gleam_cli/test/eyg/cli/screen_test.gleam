import eyg/cli/check
import eyg/cli/helpers
import eyg/cli/run
import loam/sandbox
import touch_grass/source

pub fn screen_types_test() {
  let valid = source.Code("perform Screen(Click({x: 2, y: 3}))")
  let assert #(sandbox.Returned(Ok(0)), _) =
    check.execute(valid, helpers.config) |> sandbox.run(sandbox.sandbox())
  let invalid = source.Code("perform Screen(Click({x: \"2\", y: 3}))")
  let assert #(sandbox.Returned(Error(_)), _) =
    check.execute(invalid, helpers.config) |> sandbox.run(sandbox.sandbox())
}

pub fn screen_denied_by_default_test() {
  let program =
    source.Code(
      "match perform Screen(Capture({})) {
      Error(reason) -> { perform StandardOut(reason) }
      Ok(_) -> { perform StandardOut(\"unexpected capture\") }
    }",
    )
  let assert #(sandbox.Returned(Ok(0)), machine) =
    run.execute(program, helpers.config) |> sandbox.run(sandbox.sandbox())
  let assert ["Screen capture denied." <> _] = machine.stdout
}
