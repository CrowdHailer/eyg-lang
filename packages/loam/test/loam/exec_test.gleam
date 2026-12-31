import envoy
import gleam/javascript/promise
import gleam/string
import loam/exec as host
import loam/platform/computer
import loam/sandbox
import loam/system
import touch_grass/exec
import touch_grass/source

fn shell(script, environment) {
  exec.Input(
    program: "sh",
    arguments: ["-c", script],
    directory: "/",
    environment:,
  )
}

pub fn gleam_is_found_on_the_host_path_test() {
  let input = exec.Input("gleam", ["--version"], "/", [])
  use result <- promise.map(host.run(input))
  let assert Ok(exec.Output(exit: 0, output:)) = result
  assert string.starts_with(output, "gleam ")
}

pub fn arguments_are_not_expanded_by_a_shell_test() {
  let input =
    exec.Input(
      program: "echo",
      arguments: ["hello", "$HOME"],
      directory: "/",
      environment: [],
    )
  use result <- promise.map(host.run(input))
  assert result == Ok(exec.Output(exit: 0, output: "hello $HOME\n"))
}

pub fn exit_status_and_standard_error_are_returned_test() {
  let input = shell("echo err >&2; echo out; exit 3", [])
  use result <- promise.map(host.run(input))
  assert result == Ok(exec.Output(exit: 3, output: "out\nerr\n"))
}

pub fn signal_is_reported_as_an_exit_status_test() {
  use result <- promise.map(host.run(shell("kill -TERM $$", [])))
  assert result == Ok(exec.Output(exit: 143, output: ""))
}

pub fn captures_beyond_the_frame_limit_test() {
  let input = shell("head -c 8388609 /dev/zero >&2; printf done", [])
  use result <- promise.map(host.run(input))
  let assert Ok(exec.Output(exit: 0, output:)) = result
  assert string.code_unit_size(output) == 8_388_613
  assert string.starts_with(output, "done")
}

pub fn environment_overrides_only_affect_the_child_test() {
  let assert Ok(path) = envoy.get("PATH")
  let home = envoy.get("HOME")
  let input = shell("printf '%s' \"$HOME:$PATH\"", [#("HOME", "/project")])
  use result <- promise.map(host.run(input))
  assert result == Ok(exec.Output(exit: 0, output: "/project:" <> path))
  assert envoy.get("HOME") == home
}

pub fn program_runs_in_the_directory_test() {
  let input = exec.Input(..shell("pwd", []), directory: "/usr")
  use result <- promise.map(host.run(input))
  assert result == Ok(exec.Output(exit: 0, output: "/usr\n"))
}

pub fn a_path_is_used_without_searching_test() {
  let input = exec.Input(..shell("echo ok", []), program: "../bin/sh")
  let input = exec.Input(..input, directory: "/usr")
  use result <- promise.map(host.run(input))
  assert result == Ok(exec.Output(exit: 0, output: "ok\n"))
}

pub fn path_override_is_used_for_program_lookup_test() {
  use result <- promise.map(
    host.run(shell("true", [#("PATH", "/not/a/directory")])),
  )
  let assert Error(_) = result
}

pub fn invalid_program_is_an_error_test() {
  use result <- promise.map(host.run(exec.Input("", [], "/", [])))
  let assert Error(_) = result
}

pub fn missing_program_is_an_error_test() {
  let input = exec.Input("not-a-program", [], "/", [])
  use result <- promise.map(host.run(input))
  let assert Error(reason) = result
  assert string.contains(reason, "not-a-program")
}

pub fn missing_directory_is_an_error_test() {
  let input = exec.Input(..shell("true", []), directory: "/not/a/directory")
  use result <- promise.map(host.run(input))
  let assert Error(reason) = result
  assert string.contains(reason, input.directory)
}

pub fn directory_is_relative_to_the_source_test() {
  let input = exec.Input(..shell("true", []), directory: "build")
  let assert system.Exec(requested, _) =
    computer.exec(source.Host("/project/entry.eyg"), input)
  assert requested.directory == "/project/build"
}

pub fn sandbox_answers_with_supplied_programs_test() {
  let workflow = system.exec(shell("true", []))
  let #(outcome, _) = sandbox.run(workflow, sandbox.sandbox())
  assert outcome == sandbox.Returned(Error("program not found: sh"))

  let programs = fn(input: exec.Input) {
    Ok(exec.Output(exit: 0, output: input.directory))
  }
  let sandbox = sandbox.sandbox() |> sandbox.with_programs(programs)
  let #(outcome, _) = sandbox.run(workflow, sandbox)
  assert outcome == sandbox.Returned(Ok(exec.Output(exit: 0, output: "/")))
}
