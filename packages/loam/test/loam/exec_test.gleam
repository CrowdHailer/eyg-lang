import envoy
import gleam/string
import loam/exec as host
import loam/platform/computer
import loam/sandbox
import loam/system
import touch_grass/exec
import touch_grass/source

const path = #("PATH", "/usr/bin:/bin")

fn shell(script, environment) {
  exec.Input(
    program: "sh",
    arguments: ["-c", script],
    directory: "/",
    environment:,
  )
}

pub fn program_is_found_on_the_given_path_test() {
  let input =
    exec.Input(
      program: "echo",
      arguments: ["hello", "$HOME"],
      directory: "/",
      environment: [path],
    )
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "hello $HOME\n"))
}

pub fn exit_status_and_standard_error_are_returned_test() {
  let input = shell("echo out; echo err >&2; exit 3", [path])
  assert host.run(input) == Ok(exec.Output(exit: 3, output: "out\nerr\n"))
}

pub fn only_the_given_environment_is_seen_test() {
  let before = envoy.all()
  let assert Ok(_) = envoy.get("PATH")
  // `${HOME+set}` is "set" when HOME is set, even to the empty string.
  let input = shell("echo \"[${HOME+set}][$NAME]\"", [path, #("NAME", "eyg")])
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "[][eyg]\n"))
  assert envoy.all() == before
}

pub fn program_runs_in_the_directory_test() {
  let input = exec.Input(..shell("pwd", [path]), directory: "/usr")
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "/usr\n"))
}

pub fn a_path_is_used_without_searching_test() {
  let input = exec.Input(..shell("echo ok", []), program: "../bin/sh")
  let input = exec.Input(..input, directory: "/usr")
  assert host.run(input) == Ok(exec.Output(exit: 0, output: "ok\n"))
}

pub fn program_without_path_is_not_found_test() {
  let assert Error(reason) = host.run(shell("true", []))
  assert string.contains(reason, "no PATH")
}

pub fn missing_program_is_an_error_test() {
  let input = exec.Input(..shell("true", [path]), program: "not-a-program")
  let assert Error(reason) = host.run(input)
  assert string.starts_with(reason, "program not found: not-a-program")
}

pub fn missing_directory_is_an_error_test() {
  let input = exec.Input(..shell("true", [path]), directory: "/not/a/directory")
  assert host.run(input) == Error("directory not found: /not/a/directory")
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
