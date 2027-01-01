//// The CLI runs as the user (None) unless a named role has been adopted.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/check
import eyg/cli/internal/config
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import loam/execute
import loam/os
import loam/system
import plinthx/node/fs
import plinthx/node/path
import touch_grass/harness/computer
import touch_grass/role
import touch_grass/source

pub type Role =
  role.Role(computer.Effect, source.Location)

pub fn name(role: Option(Role)) -> String {
  case role {
    None -> "user"
    Some(role) -> role.name
  }
}

pub fn directory(dirs: os.Directories) {
  path.join(dirs.config_dir, "eyg/roles")
}

pub fn list(directory: String) -> Result(List(String), String) {
  case path.is_absolute(directory) {
    False -> Error("Expected an absolute configuration directory")
    True -> {
      use names <- result.map(config.file_names(directory, ".eyg"))
      list.filter(names, fn(name) { name != "user" })
    }
  }
}

/// Only a discovered name can select a role. An invalid role never grants user access.
pub fn load(
  directory: String,
  name: String,
  state: execute.State,
) -> system.Effect(Result(Option(Role), String)) {
  case name {
    "user" -> system.Done(Ok(None))
    _ -> {
      use names <- system.try(list(directory))
      case list.contains(names, name) {
        False -> system.Done(Error("Choose a role from " <> directory))
        True -> {
          let file = path.join(directory, name <> ".eyg")
          use result <- system.map(evaluate(file, directory, name, state))
          result.map_error(result, fn(reason) { file <> ": " <> reason })
        }
      }
    }
  }
}

// Imports are relative to the role file. Both checking and evaluation are pure:
// the working directory is not an input to the definition of a role.
// TODO this should return the state
fn evaluate(file, directory, name, state) {
  use code <- system.try(fs.read_utf8(file))
  use node <- system.try(source.parse(code, source.Host(file)))
  let rules = computer.policy_spec()
  let context = infer.pure() |> infer.with_expected_type(role.type_(rules))
  use #(_, _, errors, _) <- system.then(check.check_from(
    node,
    directory,
    context,
    state,
  ))
  case errors {
    [first, ..] -> system.Done(Error(check.render_error(first)))
    [] -> {
      let work =
        expression.execute(node, [])
        |> evaluation.await
        |> execute.pure(state, expression.resume)
      use #(outcome, _) <- system.map(work)
      case outcome {
        Ok(value) ->
          role.decode(name, value, rules)
          |> result.map(Some)
          |> result.map_error(simple_debug.describe)
        Error(#(reason, location, _, stack)) ->
          Error(execute.render_error(reason, location, stack, directory))
      }
    }
  }
}
