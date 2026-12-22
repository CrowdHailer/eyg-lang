//// Run a host program for the `Exec` effect, see `touch_grass/exec`.
////
//// Programs are started with shellout, which shapes what a run can do:
//// - standard output and standard error are captured together, standard error after standard output;
//// - standard input is the terminal's;
//// - the program runs until it finishes, there is no timeout.
////
//// Shellout gives the program the CLI's environment with the given variables added.
//// For a clean environment the CLI's variables are removed while the program runs and then restored,
//// shellout runs the program synchronously so no other code sees the change.

import envoy
import filepath
import gleam/dict
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import shellout
import simplifile
import touch_grass/exec

/// Run the program, the directory must already be absolute.
pub fn run(input: exec.Input) -> Result(exec.Output, String) {
  let exec.Input(arguments:, directory:, environment:, ..) = input
  use Nil <- result.try(check_directory(directory))
  use executable <- result.try(find(input))
  let options = [shellout.SetEnvironment(environment)]
  let ran = {
    use <- without_environment
    shellout.command(executable, arguments, directory, options)
  }
  case ran {
    Ok(output) -> Ok(exec.Output(exit: 0, output:))
    Error(#(exit, output)) -> Ok(exec.Output(exit:, output:))
  }
}

fn without_environment(run: fn() -> a) -> a {
  let saved = envoy.all()
  dict.each(saved, fn(key, _) { envoy.unset(key) })
  let returned = run()
  dict.each(saved, fn(key, value) { envoy.set(key, value) })
  returned
}

fn check_directory(directory) {
  case simplifile.is_directory(directory) {
    Ok(True) -> Ok(Nil)
    _ -> Error("directory not found: " <> directory)
  }
}

/// The path of the program to run.
/// A program with a `/` is a path, relative to the directory.
/// Otherwise it is looked up in the `PATH` given in the environment, not the CLI's.
pub fn find(input: exec.Input) -> Result(String, String) {
  let exec.Input(program:, directory:, ..) = input
  case program, string.contains(program, "/") {
    "", _ -> Error("program is empty")
    _, True -> {
      let path = within(directory, program)
      case is_executable(path) {
        True -> Ok(path)
        False -> Error("program not found: " <> program)
      }
    }
    _, False ->
      case exec.variable(input, "PATH") {
        Error(Nil) ->
          Error(
            "program not found: "
            <> program
            <> ", no PATH is given in the environment",
          )
        Ok(search) ->
          search
          |> string.split(":")
          |> list.map(fn(entry) {
            // An empty entry is the current directory.
            within(directory, entry) |> filepath.join(program)
          })
          |> list.find(is_executable)
          |> result.replace_error(
            "program not found: " <> program <> ", searched PATH " <> search,
          )
      }
  }
}

fn within(directory, path) {
  case filepath.is_absolute(path) {
    True -> path
    False -> filepath.join(directory, path)
  }
}

fn is_executable(path) {
  case simplifile.file_info(path) {
    Ok(info) ->
      simplifile.file_info_type(info) == simplifile.File
      && int.bitwise_and(info.mode, 0o111) != 0
    Error(_) -> False
  }
}
