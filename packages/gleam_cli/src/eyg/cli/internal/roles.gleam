//// The CLI runs as the user (None) unless a named role has been adopted.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/cli/internal/config
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/sdk/check
import eyg/sdk/runtime
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import loam/execute
import loam/os
import loam/system
import plinthx/node/fs
import plinthx/node/path
import touch_grass/file_system
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/role
import touch_grass/source

pub fn name(role: Option(runtime.Role)) -> String {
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
) -> system.Effect(Result(Option(runtime.Role), String)) {
  case name {
    "user" -> system.Done(Ok(None))
    _ -> {
      use names <- system.try(list(directory))
      case list.contains(names, name) {
        False -> system.Done(Error("Choose a role from " <> directory))
        True -> {
          let file = path.join(directory, name <> ".eyg")
          let rules = computer.policy_spec()
          use value <- load_file(file, directory, state, role.type_(rules))
          role.decode(name, value, rules)
        }
      }
    }
  }
}

// TODO this moves to touch_grass but without depending on a specific filesystem implementation.
pub fn load_policy(file: String, cwd: String, state: execute.State) {
  let rules = computer.policy_spec()
  use value <- load_file(file, cwd, state, policy.type_(rules))
  use gates <- result.map(policy.decode_policy(rules, value))
  role.Role(file, role.Cyan, gates)
}

fn load_file(file, cwd, state, expected, decode) {
  use result <- system.map(evaluate(file, cwd, state, expected))
  result
  |> result.try(fn(value) {
    decode(value) |> result.map_error(simple_debug.describe)
  })
  |> result.map(Some)
  |> result.map_error(fn(reason) { file <> ": " <> reason })
}

// Imports are relative to the role file. Both checking and evaluation are pure:
// the working directory is not an input to the definition of a role.
// TODO this should return the state
fn evaluate(file, directory, state, expected) {
  use file <- system.try(
    file_system.resolve_path(Some(directory), file)
    |> result.replace_error("invalid file path"),
  )
  use code <- system.try(fs.read_utf8(file))
  use node <- system.try(source.parse(code, source.Host(file)))
  let context = infer.pure() |> infer.with_expected_type(expected)
  use #(_, _, errors, analysis) <- system.then(check.check_from(
    node,
    directory,
    context,
    state,
  ))
  case errors {
    [_, ..] ->
      check.render_errors(errors, analysis, context, state)
      |> Error
      |> system.Done
    [] -> {
      let work =
        expression.execute(node, [])
        |> evaluation.await
        |> execute.pure(state, expression.resume)
      use #(outcome, _) <- system.map(work)
      case outcome {
        Ok(value) -> Ok(value)
        Error(#(reason, location, _, stack)) ->
          Error(execute.render_error(reason, location, stack, directory))
      }
    }
  }
}
