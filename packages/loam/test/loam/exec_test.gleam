import envoy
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
  let assert Ok(exec.Output(exit: 0, output:)) = host.run(input)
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
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "hello $HOME\n"))
}

pub fn exit_status_and_standard_error_are_returned_test() {
  let input = shell("echo out; echo err >&2; exit 3", [])
  assert host.run(input) == Ok(exec.Output(exit: 3, output: "out\nerr\n"))
}

pub fn environment_overrides_only_affect_the_child_test() {
  let assert Ok(path) = envoy.get("PATH")
  let home = envoy.get("HOME")
  let input = shell("printf '%s' \"$HOME:$PATH\"", [#("HOME", "/project")])
  assert host.run(input)
    == Ok(exec.Output(exit: 0, output: "/project:" <> path))
  assert envoy.get("HOME") == home
}

pub fn program_runs_in_the_directory_test() {
  let input = exec.Input(..shell("pwd", []), directory: "/usr")
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "/usr\n"))
}

pub fn a_path_is_used_without_searching_test() {
  let input = exec.Input(..shell("echo ok", []), program: "../bin/sh")
  let input = exec.Input(..input, directory: "/usr")
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "ok\n"))
}

pub fn path_override_is_used_for_program_lookup_test() {
  let assert Error(_) = host.run(shell("true", [#("PATH", "/not/a/directory")]))
}

pub fn invalid_program_is_an_error_test() {
  let assert Error(_) = host.run(exec.Input("", [], "/", []))
}

pub fn missing_program_is_an_error_test() {
  let input = exec.Input("not-a-program", [], "/", [])
  let assert Error(reason) = host.run(input)
  assert string.contains(reason, "not-a-program")
}

pub fn missing_directory_is_an_error_test() {
  let input = exec.Input(..shell("true", []), directory: "/not/a/directory")
  let assert Error(reason) = host.run(input)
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

pub fn binary_streams_are_preserved_test() {
  let input = shell("cat; printf '\\376' >&2; exit 3", [])
  assert host.run_binary(input, <<0, 255>>, 1024, 5000)
    == Ok(#(3, <<0, 255>>, <<254>>))
}
