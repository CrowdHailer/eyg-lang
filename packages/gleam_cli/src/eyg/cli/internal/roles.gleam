//// The CLI runs as the user (None) unless a named role has been adopted.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding
import eyg/analysis/type_/binding/error
import eyg/analysis/type_/binding/unify
import eyg/analysis/type_/isomorphic as t
import eyg/cli/internal/config
import eyg/hub/cache
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import loam/check
import loam/execute
import loam/os
import loam/system
import plinthx/node/path
import touch_grass/env
import touch_grass/file_system
import touch_grass/harness/computer
import touch_grass/interface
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

pub fn directory(dirs: os.Directories) {
  path.join(dirs.config_dir, "eyg/roles")
}

fn location(host, dirs) {
  case host {
    system.Local -> directory(dirs)
    system.Workspace(..) -> "/.eyg/roles"
  }
}

pub fn list(host, dirs) -> Result(List(String), String) {
  let directory = location(host, dirs)
  case path.is_absolute(directory) {
    False -> Error("Expected an absolute configuration directory")
    True -> {
      use names <- result.map(config.file_names(host, directory, ".eyg"))
      list.filter(names, fn(name) { name != "user" })
    }
  }
}

/// Only a discovered name can select a role. An invalid role never grants user access.
pub fn load(
  host: system.Host,
  dirs: os.Directories,
  name: String,
  state: execute.State,
) -> system.Effect(Result(Option(Role), String)) {
  try_load(host, dirs, name, state) |> report_error
}

/// Keep missing references available to the TUI while it has fetches in flight.
pub fn try_load(
  host: system.Host,
  dirs: os.Directories,
  name: String,
  state: execute.State,
) -> system.Effect(Result(Option(Role), LoadError)) {
  case name {
    "user" -> system.Done(Ok(None))
    _ -> {
      use names <- system.try(result.map_error(list(host, dirs), invalid))
      let directory = location(host, dirs)
      case list.contains(names, name) {
        False -> system.Done(Error(invalid("Choose a role from " <> directory)))
        True -> {
          let file = directory <> "/" <> name <> ".eyg"
          load_file(file, directory, state, Some(name))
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

pub fn load_policy(file: String, cwd: String, state: execute.State) {
  load_file(file, cwd, state, None) |> report_error
}

fn load_file(file, cwd, state, name) {
  use result <- system.map(evaluate(file, cwd, state, name))
  result
  |> result.map(Some)
  |> result.map_error(fn(error) {
    LoadError(..error, message: file <> ": " <> error.message)
  })
}

// Role files and their imports are pure. Only a policy initializer can read Env.
fn evaluate(file, directory, state, name) {
  let display_name = option.unwrap(name, file)
  use file <- system.try(
    file_system.resolve_path(Some(directory), file)
    |> result.replace_error(invalid("invalid file path")),
  )
  use code <- system.then(system.read_file(file))
  use code <- system.try(result.map_error(code, invalid))
  use node <- system.try(
    source.parse(code, source.Host(file)) |> result.map_error(invalid),
  )
  let context = infer.pure()
  let #(field, bindings) = binding.mono(context.level, context.bindings)
  let expected = case name {
    Some(_) -> role.type_with_policy(field)
    None -> field
  }
  let context =
    infer.Context(..context, bindings:, expected_type: Some(expected))
  use #(_, _, errors, analysis) <- system.then(check.check_from(
    node,
    directory,
    context,
    state,
  ))
  let rules = computer.policy_spec()
  use _ <- system.try(case errors {
    [first, ..] -> {
      let pending =
        error.missing_references(errors)
        |> list.find(cache.reference_in_progress(state.cache, _))
        |> option.from_result
      Error(LoadError(check.render_error(first), pending))
    }
    [] -> check_policy(field, policy.type_(rules), analysis, context.level)
  })
  let work =
    expression.execute(node, [])
    |> evaluation.await
    |> execute.pure(state, expression.resume)
  use #(outcome, state) <- system.then(work)
  use value <- system.try(
    result.map_error(outcome, fn(debug) {
      let #(reason, location, _, stack) = debug
      invalid(execute.render_error(reason, location, stack, directory))
    }),
  )
  let fields = case name {
    Some(_) -> role.fields(value)
    None -> Ok(#(role.Cyan, value))
  }
  use #(colour, definition) <- system.try(result.map_error(fields, decode_error))
  use gates <- system.map(initialise(definition, node.1, state))
  use gates <- result.try(gates)
  use policy <- result.map(
    policy.decode_policy(rules, gates) |> result.map_error(decode_error),
  )
  role.Role(display_name, colour, policy)
}

fn decode_error(reason) {
  invalid(simple_debug.describe(reason))
}

// Check the inferred field directly so supporting both records and functions
// never requires a second pass over the file or its imports.
fn check_policy(field, gates, analysis: infer.Analysis(_), level) {
  let actual = binding.resolve(field, analysis.bindings)
  let expected = case actual {
    t.Fun(_, t.Empty, _) -> t.Fun(t.unit, t.Empty, gates)
    t.Fun(..) ->
      t.Fun(
        t.unit,
        t.EffectExtend(env.label, #(env.lift(), env.lower()), t.Empty),
        gates,
      )
    _ -> gates
  }
  use #(reason, bindings) <- result.map_error(unify.unify_with_bindings(
    actual,
    expected,
    level,
    analysis.bindings,
  ))
  invalid(
    check.render_error(#(analysis.original.1, error.resolve(reason, bindings))),
  )
}

fn initialise(definition, meta, state) {
  case definition {
    v.Record(_) -> system.Done(Ok(definition))
    _ -> {
      let allowed = interface.take(computer.effects(), [env.label])
      let work =
        expression.call(definition, [#(v.unit(), meta)])
        |> evaluation.await
        |> execute.with_effects(state, expression.resume, allowed)
      use #(outcome, _) <- system.map(work)
      // Trace arguments may contain values read from the environment.
      result.replace_error(outcome, invalid("policy initialization failed"))
    }
  }
}
