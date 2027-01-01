//// An in memory computer for one attempt at a task.
////
//// A program has the same type checker and effects as in the CLI, files and time are in
//// memory and requests are answered by the world of the task.
//// Nothing is random so that the same program always has the same outcome.

import eyg/evals/task
import eyg/interpreter/value as v
import eyg/sdk
import filepath
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import loam/sandbox
import loam/system
import touch_grass/source

/// A server written in EYG, it is a record with the fields:
///
/// - `state` at the start.
/// - `fetch` answers a request, `(request, state) -> { {response, state} }`.
/// - `inspect` is optional. When it exists the outcome is `{value, world}`, with the value
///   returned by the program and what inspect returns for the final state.
pub type World {
  World(state: sdk.Value, fetch: sdk.Value, inspect: Option(sdk.Value))
}

pub type Workspace {
  Workspace(
    session: sdk.Session,
    sandbox: sandbox.Sandbox(Nil),
    world: Option(World),
  )
}

/// A task with everything read and evaluated, attempts need no files or network.
pub type Ready {
  Ready(
    task: task.Task,
    expected: sdk.Value,
    workspace: Workspace,
    /// When the answer is a function it is called with each of these.
    inputs: Option(List(sdk.Value)),
  )
}

pub const directory = "/work"

/// Steps of the interpreter a program can take, up to fifteen seconds of work.
/// A direct solution of every task uses far fewer, an exponential one does not finish.
pub const fuel = 20_000_000

pub fn prepare(
  session: sdk.Session,
  task: task.Task,
) -> system.Effect(Result(Ready, String)) {
  use expected <- system.then(evaluate_file(session, task, "expected.eyg"))
  use #(expected, session) <- system.try(expected)
  use inputs <- system.then(case task.has_inputs {
    False -> system.Done(Ok(None))
    True -> {
      use inputs <- system.map(evaluate_file(session, task, "inputs.eyg"))
      case inputs {
        Ok(#(v.LinkedList(inputs), _)) -> Ok(Some(inputs))
        Ok(_) -> Error(task.name <> ": the inputs are not a list")
        Error(reason) -> Error(reason)
      }
    }
  })
  use inputs <- system.try(inputs)
  use world <- system.map(case task.has_world {
    False -> system.Done(Ok(#(None, session)))
    True -> {
      use world <- system.map(evaluate_file(session, task, "world.eyg"))
      use #(world, session) <- result.try(world)
      cast_world(world)
      |> result.map(fn(world) { #(Some(world), session) })
      |> result.replace_error(task.name <> ": the world is missing a field")
    }
  })
  use #(world, session) <- result.map(world)
  let files =
    list.map(task.files, fn(file) {
      #(filepath.join(directory, file.0), file.1)
    })
  let sandbox =
    sandbox.sandbox()
    |> sandbox.with_directory(directory)
    |> sandbox.with_files(files)
    |> sandbox.with_cwd(directory)
  let context = sdk.new(directory).context
  let session = sdk.Session(..session, context:, fuel:)
  let workspace = Workspace(session:, sandbox:, world:)
  Ready(task:, expected:, workspace:, inputs:)
}

fn evaluate_file(session, task: task.Task, name) {
  let path = filepath.join(task.directory, name)
  use program <- system.then(sdk.load(session, path))
  let describe = fn(failure: sdk.Failure) { path <> ": " <> failure.message }
  use program <- system.try(result.map_error(program, describe))
  use #(result, session) <- system.map(sdk.evaluate(session, program))
  result.map(result, fn(value) { #(value, session) })
  |> result.map_error(describe)
}

fn cast_world(value) {
  case value {
    v.Record(fields) -> {
      use state <- result.try(dict.get(fields, "state"))
      use fetch <- result.map(dict.get(fields, "fetch"))
      let inspect = dict.get(fields, "inspect") |> option.from_result
      World(state:, fetch:, inspect:)
    }
    _ -> Error(Nil)
  }
}

/// Check and run code, files and the world keep their changes for the next run.
pub fn run(
  workspace: Workspace,
  code: String,
) -> #(Result(sdk.Value, sdk.Failure), Workspace) {
  let Workspace(session:, world:, ..) = workspace
  sdk.check_and_run(session, code, handler(session), world)
  |> within(workspace)
}

/// Run code that does not type check, to tell a program that is wrong from one that the
/// checker does not accept.
pub fn run_unchecked(
  workspace: Workspace,
  code: String,
) -> #(Result(sdk.Value, sdk.Failure), Workspace) {
  let Workspace(session:, world:, ..) = workspace
  case sdk.parse(code) {
    Error(failure) -> #(Error(failure), workspace)
    Ok(program) ->
      sdk.drive(sdk.start(session, program), session, handler(session), world)
      |> within(workspace)
  }
}

fn within(work, workspace: Workspace) {
  case sandbox.run(work, workspace.sandbox) {
    #(sandbox.Returned(#(result, session, world)), sandbox) -> #(
      result,
      Workspace(session:, sandbox:, world:),
    )
    #(sandbox.Exited(status), sandbox) -> {
      let reason = "error: exited with status " <> int.to_string(status)
      #(
        Error(sdk.Failure(sdk.Runtime, reason)),
        Workspace(..workspace, sandbox:),
      )
    }
  }
}

fn handler(session) -> sdk.Handler(Option(World)) {
  let on_computer = sdk.on_computer(session)
  fn(label, input, location: source.Location, world) {
    case label, world {
      "Fetch", Some(world) -> fetch(session, input, world)
      // There are no fixtures for these so they are not available.
      "Random", _ | "Flip", _ | "CreateKey", _ | "Exec", _ | "StandardIn", _ ->
        sdk.unhandled(label, input, world)
      _, _ -> on_computer(label, input, location, world)
    }
  }
}

fn fetch(session, request, world: World) {
  let call = sdk.call(session, world.fetch, [request, world.state])
  use #(result, _, Nil) <- system.map(sdk.drive(
    call,
    session,
    helpers(session),
    Nil,
  ))
  let assert Ok(v.Record(fields)) = result as "the world failed"
  let assert Ok(response) = dict.get(fields, "response")
  let assert Ok(state) = dict.get(fields, "state")
  #(Ok(response), Some(World(..world, state:)))
}

/// A world can parse JSON but has no other effects.
fn helpers(session) {
  let on_computer = sdk.on_computer(session)
  fn(label, input, location, acc) {
    case label {
      "DecodeJSON" -> on_computer(label, input, location, acc)
      _ -> sdk.unhandled(label, input, acc)
    }
  }
}

/// The value to compare with the expected one.
pub fn outcome(
  ready: Ready,
  after: Workspace,
  value: sdk.Value,
) -> Result(sdk.Value, sdk.Failure) {
  let pure = fn(function, arguments) {
    let Workspace(session:, sandbox:, ..) = after
    let work =
      sdk.call(session, function, arguments)
      |> sdk.drive(session, helpers(session), Nil)
    let assert #(sandbox.Returned(#(result, _, _)), _) =
      sandbox.run(work, sandbox)
    result
  }
  case ready.inputs, after.world {
    Some(inputs), _ ->
      list.try_map(inputs, fn(input) { pure(value, [input]) })
      |> result.map(v.LinkedList)
    None, Some(World(inspect: Some(inspect), state:, ..)) -> {
      use world <- result.map(pure(inspect, [state]))
      v.Record(dict.from_list([#("value", value), #("world", world)]))
    }
    _, _ -> Ok(value)
  }
}
