//// The CLI runs as the user (None) unless a named role has been adopted.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/error
import eyg/hub/cache
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/ir/tree as ir
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/check
import loam/execute
import loam/os
import loam/system
import loam/workspace
import plinthx/node/path
import simplifile
import touch_grass/file_system
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/role
import touch_grass/source

pub type Role =
  role.Role(computer.Effect, source.Location)

pub type LoadError {
  LoadError(message: String, pending: Option(ir.Reference))
}

pub fn name(role: Option(Role)) -> String {
  case role {
    None -> "user"
    Some(role) -> role.name
  }
}

/// A workspace has its own roles, its paths are from the root of the workspace.
pub fn directory(dirs: os.Directories, workspace: Option(workspace.Workspace)) {
  case workspace {
    None -> path.join(dirs.config_dir, "eyg/roles")
    Some(_) -> "/.eyg/roles"
  }
}

pub fn list(directory: String) -> system.Effect(Result(List(String), String)) {
  use files <- system.map(system.read_directory(directory))
  case files {
    Ok(files) ->
      list.filter_map(files, role_name) |> list.sort(string.compare) |> Ok
    Error(simplifile.Enoent) -> Ok([])
    Error(_) -> Error("Cannot list " <> directory)
  }
}

fn role_name(file) {
  case string.ends_with(file, ".eyg"), file {
    False, _ | _, "." <> _ | _, "user.eyg" -> Error(Nil)
    True, _ -> Ok(string.drop_end(file, 4))
  }
}

/// Only a discovered name can select a role. An invalid role never grants user access.
pub fn load(
  directory: String,
  name: String,
  state: execute.State,
) -> system.Effect(Result(Option(Role), String)) {
  try_load(directory, name, state) |> report_error
}

/// Keep missing references available to the TUI while it has fetches in flight.
pub fn try_load(
  directory: String,
  name: String,
  state: execute.State,
) -> system.Effect(Result(Option(Role), LoadError)) {
  case name {
    "user" -> system.Done(Ok(None))
    _ -> {
      use names <- system.then(list(directory))
      use names <- system.try(result.map_error(names, invalid))
      case list.contains(names, name) {
        False -> system.Done(Error(invalid("Choose a role from " <> directory)))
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

fn invalid(reason) {
  LoadError(reason, None)
}

fn report_error(load) {
  use loaded <- system.map(load)
  result.map_error(loaded, fn(error: LoadError) { error.message })
}

// TODO this moves to touch_grass but without depending on a specific filesystem implementation.
pub fn load_policy(file: String, cwd: String, state: execute.State) {
  let rules = computer.policy_spec()
  let decode = fn(value) {
    use gates <- result.map(policy.decode_policy(rules, value))
    role.Role(file, role.Cyan, gates)
  }
  load_file(file, cwd, state, policy.type_(rules), decode) |> report_error
}

fn load_file(file, cwd, state, expected, decode) {
  use result <- system.map(evaluate(file, cwd, state, expected))
  result
  |> result.try(fn(value) {
    use reason <- result.map_error(decode(value))
    invalid(simple_debug.describe(reason))
  })
  |> result.map(Some)
  |> result.map_error(fn(error) {
    LoadError(..error, message: file <> ": " <> error.message)
  })
}

// Imports are relative to the role file. Both checking and evaluation are pure:
// the working directory is not an input to the definition of a role.
// TODO this should return the state
fn evaluate(file, directory, state, expected) {
  use file <- system.try(
    file_system.resolve_path(Some(directory), file)
    |> result.replace_error(invalid("invalid file path")),
  )
  use code <- system.then(system.read_file(file))
  use code <- system.try(result.map_error(code, invalid))
  use node <- system.try(
    source.parse(code, source.Host(file)) |> result.map_error(invalid),
  )
  let context = infer.pure() |> infer.with_expected_type(expected)
  use #(_, _, errors, _) <- system.then(check.check_from(
    node,
    directory,
    context,
    state,
  ))
  case errors {
    [first, ..] -> {
      let pending =
        error.missing_references(errors)
        |> list.find(cache.reference_in_progress(state.cache, _))
        |> option.from_result
      system.Done(Error(LoadError(check.render_error(first), pending)))
    }
    [] -> {
      let work =
        expression.execute(node, [])
        |> evaluation.await
        |> execute.pure(state, expression.resume)
      use #(outcome, _) <- system.map(work)
      case outcome {
        Ok(value) -> Ok(value)
        Error(#(reason, location, _, stack)) ->
          execute.render_error(reason, location, stack, directory)
          |> invalid
          |> Error
      }
    }
  }
}
