import eyg/evals/grade
import eyg/evals/helpers
import eyg/sdk
import gleam/list

fn label(ready, code) {
  grade.label(grade.program(ready, code))
}

pub fn verdicts_test() {
  let cases = [
    #("!int_add(1, 2)", "passed"),
    #("!int_add(1, 1)", "wrong"),
    #("let a = 3 a", "hardcoded"),
    #("let", "syntax"),
    #("!int_add(1, \"2\")", "type"),
    #("perform Exit(1)", "runtime"),
    #("!fix((self, x) -> { self(x) })(1)", "out of fuel"),
  ]
  use #(code, expected) <- list.each(cases)
  assert expected == label(helpers.sum(), code) as code
}

pub fn a_program_with_a_type_error_can_still_be_right_test() {
  let code = "let _ = (x) -> { !int_add(x, \"\") } !int_add(1, 2)"
  let assert grade.Unchecked(_) = grade.program(helpers.sum(), code)
}

pub fn effects_without_fixtures_are_unavailable_test() {
  let assert grade.Failed(sdk.Failure(sdk.Runtime, _)) =
    grade.program(helpers.sum(), "perform Random(10)")
}

pub fn files_are_in_the_working_directory_test() {
  let ready =
    helpers.ready([
      #("prompt.md", "Read a/b.txt"),
      #("expected.eyg", "\"hi\""),
      #("files/a/b.txt", "hi"),
    ])
  let code =
    "match perform ReadFile({path: \"a/b.txt\", offset: 0, limit: 10}) {
  Ok(bytes) -> { match !string_from_binary(bytes) { Ok(text) -> { text } Error(_) -> { \"\" } } }
  Error(reason) -> { reason }
}"
  assert "passed" == label(ready, code)
}

pub fn a_function_is_called_with_each_input_test() {
  let ready =
    helpers.ready([
      #("prompt.md", "Double"),
      #("inputs.eyg", "[1, 2]"),
      #("expected.eyg", "[2, 4]"),
    ])
  assert "passed" == label(ready, "(x) -> { !int_add(x, x) }")
  assert "wrong" == label(ready, "(x) -> { !int_add(x, 1) }")
  assert "runtime" == label(ready, "3")
}

pub fn the_state_of_the_world_is_graded_test() {
  let ready =
    helpers.ready([
      #("prompt.md", "Get two paths"),
      #("world.eyg", helpers.world),
      #("expected.eyg", "{value: 2, world: 2}"),
    ])
  assert "passed"
    == label(ready, helpers.get <> "let _ = get(\"/\") get(\"/\")")
  // The value is right but the request was not made.
  assert "wrong" == label(ready, helpers.get <> "!int_add(get(\"/\"), 1)")
}
