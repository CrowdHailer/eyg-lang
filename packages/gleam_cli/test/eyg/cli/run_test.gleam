import birdie
import eyg/cli/helpers
import eyg/cli/run
import eyg/sdk/runtime
import gleam/javascript/promise
import loam/system
import simplifile
import touch_grass/source

fn run_input(input) {
  let assert Ok(cwd) = simplifile.current_directory()
  let context = runtime.Context(..helpers.user, cwd:)
  system.run(run.execute(input, context, helpers.state()))
}

pub fn print_error_in_import_test() {
  use return <- promise.map(
    run_input(source.File(
      "././././test/fixtures/../fixtures/bad_function_in_import.eyg",
    )),
  )
  let assert Error(reason) = return
  birdie.snap(reason, title: "error in imported function")
}

pub fn abort_in_nested_helper_test() {
  use return <- promise.map(
    run_input(source.File("./test/fixtures/abort_main.eyg")),
  )
  let assert Error(reason) = return
  birdie.snap(reason, title: "abort in nested helper")
}

pub fn file_effects_are_source_relative_test() {
  use return <- promise.map(
    run_input(source.File("./test/fixtures/source_relative/main.eyg")),
  )
  let assert Ok(0) = return
}

pub fn cwd_effect_allows_inline_code_to_read_invocation_files_test() {
  use return <- promise.map(
    run_input(source.Code(
      "let cwd = match perform CWD({}) {
  Ok(cwd) -> { cwd }
  Error(_) -> { !never(perform Abort(\"unspecified cwd\")) }
}
let path = !string_append(cwd, \"/test/fixtures/hello.txt\")
match perform ReadFile({path, offset: 0, limit: 100}) {
  Ok(bytes) -> {
    match !equal(bytes, !string_to_binary(\"Hello, World!\")) {
      True(_) -> { 0 }
      False(_) -> { !never(perform Abort(\"wrong contents\")) }
    }
  }
  Error(reason) -> { !never(perform Abort(reason)) }
}",
    )),
  )
  let assert Ok(0) = return
}

pub fn inline_absolute_import_works_test() {
  let assert Ok(cwd) = simplifile.current_directory()
  let path = cwd <> "/test/fixtures/source_relative/value.eyg"
  let code = "let value = import \"" <> path <> "\"
match !equal(value, 5) {
  True(_) -> { 0 }
  False(_) -> { !never(perform Abort(\"wrong value\")) }
}"
  use return <- promise.map(run_input(source.Code(code)))
  let assert Ok(0) = return
}
