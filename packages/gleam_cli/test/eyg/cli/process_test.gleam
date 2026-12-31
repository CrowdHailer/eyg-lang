import eyg/cli/check
import eyg/cli/helpers
import eyg/cli/run
import gleam/javascript/promise
import loam/sandbox
import loam/system
import touch_grass/source

pub fn process_integration_test() {
  let input = source.File("test/fixtures/process.eyg")
  use result <- promise.map(system.run(run.execute(input, helpers.config)))
  assert result == Ok(0)
}

pub fn process_types_test() {
  let input =
    source.Code(
      "perform Spawn({
      program: \"cat\", arguments: [], directory: \".\", environment: [],
      inherit_environment: False({}), pipes: [{fd: 3, read: True({})}]
    })",
    )
  let assert #(sandbox.Returned(Ok(0)), _) =
    check.execute(input, helpers.config) |> sandbox.run(sandbox.sandbox())
  let invalid = source.Code("perform ProcessStop(1234)")
  let assert #(sandbox.Returned(Error(_)), _) =
    check.execute(invalid, helpers.config) |> sandbox.run(sandbox.sandbox())
}

pub fn spawn_wasm_types_test() {
  let input =
    source.Code(
      "match perform SpawnWasm({module: !string_to_binary(\"\"), arguments: [], directory: \".\"}) {
       Ok(id) -> { perform ProcessStop(id) }
       Error(reason) -> { Error(reason) }
     }",
    )
  let assert #(sandbox.Returned(Ok(0)), _) =
    check.execute(input, helpers.config) |> sandbox.run(sandbox.sandbox())
  let invalid =
    source.Code(
      "perform SpawnWasm({module: 1, arguments: [], directory: \".\"})",
    )
  let assert #(sandbox.Returned(Error(_)), _) =
    check.execute(invalid, helpers.config) |> sandbox.run(sandbox.sandbox())
}

pub fn window_requires_its_own_grant_and_local_display_test() {
  let input =
    source.Code(
      "match perform SpawnWindow({module: !string_to_binary(\"\"), arguments: [], directory: \".\"}) {
        Error(reason) -> { perform StandardOut(reason) }
        Ok(_) -> { perform StandardOut(\"unexpected window\") }
      }",
    )
  let attempt = fn(machine) {
    let assert #(sandbox.Returned(Ok(0)), machine) =
      run.execute(input, helpers.config) |> sandbox.run(machine)
    machine.stdout
  }
  let screen_only =
    sandbox.sandbox()
    |> sandbox.with_env("EYG_SCREEN_CAPTURE", "1")
    |> sandbox.with_env("EYG_SCREEN_INPUT", "1")
    |> sandbox.with_env("EYG_SCREEN_DISPLAY", ":2")
  let assert ["Window denied." <> _] = attempt(screen_only)
  let window_only =
    sandbox.sandbox()
    |> sandbox.with_env("EYG_WINDOW", "1")
    |> sandbox.with_env("DISPLAY", ":1")
  let assert ["Set EYG_SCREEN_DISPLAY" <> _] = attempt(window_only)
  let assert ["Set EYG_SCREEN_DISPLAY" <> _] =
    attempt(sandbox.with_env(window_only, "EYG_SCREEN_DISPLAY", "remote:1"))
  let assert ["No WASI runner supplied"] =
    attempt(sandbox.with_env(window_only, "EYG_SCREEN_DISPLAY", ":1"))
}
