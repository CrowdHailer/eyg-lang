//// Parse, check and run EYG programs from a host program.
////
//// Nothing in this package touches the outside world.
//// A function that needs the world returns a `system.Effect` describing what it needs.
//// Run that effect for real with `loam/system.run` or in memory with `loam/sandbox.run`.
////
//// Use `run` for a program that works on the computer, `evaluate` for a pure program and
//// `drive` to answer effects yourself, for example to mock a server.
//// `start` is the lowest level, the program stops at each effect and the host resumes it.

import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/debug
import eyg/hub/cache
import eyg/interpreter/break
import eyg/interpreter/builtin
import eyg/interpreter/state
import eyg/ir/tree as ir
import eyg/parser
import eyg/parser/diagnostic
import eyg/sdk/check
import eyg/sdk/runtime
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import loam/execute
import loam/platform/computer
import loam/source as source_io
import loam/system
import ogre/origin
import touch_grass/interface
import touch_grass/policy
import touch_grass/source

pub type Program =
  ir.Node(source.Location)

pub type Value =
  state.Value(source.Location)

pub type Reason =
  state.Reason(source.Location)

/// Why a program has no value, the message is written for a person or an agent to act on.
pub type Failure {
  Failure(kind: Kind, message: String)
}

pub type Kind {
  /// The source is not a program.
  Syntax
  /// The program does not type check.
  Type
  /// The program stopped, this includes effects that were not answered.
  Runtime
  /// The program used all its fuel.
  OutOfFuel
}

pub type Session {
  Session(
    context: runtime.Context,
    /// Modules already loaded from the hub, they are not fetched again.
    references: execute.State,
    /// The interpreter steps a program can take.
    /// A count of steps, unlike a timeout, gives the same answer on every computer.
    fuel: Int,
  )
}

/// Enough for about half a minute of work.
pub const default_fuel = 50_000_000

/// A session for the directory with access to every effect.
pub fn new(cwd: String) -> Session {
  Session(
    context: runtime.Context(cwd, None),
    references: execute.State(origin.https("eyg.run"), cache.empty()),
    fuel: default_fuel,
  )
}

/// Load the latest release of packages so that programs using them need no network.
pub fn prepare(
  session: Session,
  packages: List(String),
) -> system.Effect(Result(Session, String)) {
  use references <- system.map(
    system.fold(packages, Ok(session.references), fn(acc, package) {
      use references <- system.try(acc)
      use #(found, references) <- system.map(execute.lookup_package(
        package,
        references,
      ))
      result.replace(found, references)
      |> result.replace_error("could not load package @" <> package)
    }),
  )
  result.map(references, fn(references) { Session(..session, references:) })
}

/// Parse EYG text or JSON.
pub fn parse(code: String) -> Result(Program, Failure) {
  source.parse_input(code, source.Code(code))
  |> result.map_error(Failure(Syntax, _))
}

/// Read and parse a file, imports and file effects are relative to it.
pub fn load(
  session: Session,
  path: String,
) -> system.Effect(Result(Program, Failure)) {
  source_io.load_from(source.File(path), session.context.cwd)
  |> system.map(result.map_error(_, Failure(Syntax, _)))
}

/// The type of a program that only performs effects available in the session.
pub fn check(
  session: Session,
  program: Program,
) -> system.Effect(Result(String, Failure)) {
  check_with(session, program, runtime.interfaces(session.context))
}

/// The type of a program, allowing only the effects given.
pub fn check_with(
  session: Session,
  program: Program,
  effects: interface.Harness(_, _),
) -> system.Effect(Result(String, Failure)) {
  let context = infer.pure() |> infer.with_effects(interface.types(effects))
  use #(_, type_, errors, analysis) <- system.map(check.check_from(
    program,
    session.context.cwd,
    context,
    session.references,
  ))
  case errors {
    [] -> Ok(debug.render_type(type_))
    _ ->
      check.render_errors(errors, analysis, context, session.references)
      |> Failure(Type, _)
      |> Error
  }
}

/// A program runs until it is finished or needs something from the host.
/// Fuel carries over each pause.
pub type Progress {
  Finished(Result(Value, Failure))
  Performed(
    label: String,
    input: Value,
    location: source.Location,
    resume: fn(Result(Value, Reason)) -> Progress,
  )
  Referenced(
    reference: ir.Reference,
    location: source.Location,
    resume: fn(Result(Value, Reason)) -> Progress,
  )
}

pub fn start(session: Session, program: Program) -> Progress {
  state.step(state.E(program), builtin.default([]), state.Empty)
  |> advance(session.fuel, session.context.cwd)
}

/// Call a function returned by an earlier program.
pub fn call(
  session: Session,
  function: Value,
  arguments: List(Value),
) -> Progress {
  let env = builtin.default([])
  let location = source.Location(source.Inline, source.Json)
  let stack =
    list.fold_right(arguments, state.Empty, fn(rest, argument) {
      state.Stack(state.CallWith(argument, env), location, rest)
    })
  state.step(state.V(function), env, stack)
  |> advance(session.fuel, session.context.cwd)
}

fn advance(next, fuel, cwd) -> Progress {
  case next {
    state.Loop(control, env, stack) if fuel > 0 ->
      advance(state.step(control, env, stack), fuel - 1, cwd)
    state.Loop(..) ->
      Finished(
        Error(Failure(
          OutOfFuel,
          "error: the program did not finish within its limit of steps\n"
            <> "hint: check that recursion ends, or do less work",
        )),
      )
    state.Break(Ok(value)) -> Finished(Ok(value))
    state.Break(Error(#(reason, location, env, stack))) -> {
      let resume = fn(reply) {
        case reply {
          Ok(value) ->
            advance(state.step(state.V(value), env, stack), fuel, cwd)
          Error(reason) -> Finished(stopped(reason, location, stack, cwd))
        }
      }
      case reason {
        break.UnhandledEffect(label, input) ->
          Performed(label, input, location, resume)
        break.UndefinedReference(reference) ->
          Referenced(reference, location, resume)
        _ -> Finished(stopped(reason, location, stack, cwd))
      }
    }
  }
}

fn stopped(reason, location, stack, cwd) {
  execute.render_error(reason, location, stack, cwd)
  |> Failure(Runtime, _)
  |> Error
}

/// Answer an effect, handlers pass on the effects they do not know with `unhandled`.
pub type Handler(s) =
  fn(String, Value, source.Location, s) ->
    system.Effect(#(Result(Value, Reason), s))

/// Run to the end, references are loaded and effects are answered by the handler.
pub fn drive(
  progress: Progress,
  session: Session,
  handler: Handler(s),
  acc: s,
) -> system.Effect(#(Result(Value, Failure), Session, s)) {
  case progress {
    Finished(result) -> system.Done(#(result, session, acc))
    Performed(label:, input:, location:, resume:) -> {
      use #(reply, acc) <- system.then(handler(label, input, location, acc))
      drive(resume(reply), session, handler, acc)
    }
    Referenced(..) -> {
      use #(progress, session) <- system.then(load_reference(progress, session))
      drive(progress, session, handler, acc)
    }
  }
}

/// Load the module if the program is waiting for one.
pub fn load_reference(
  progress: Progress,
  session: Session,
) -> system.Effect(#(Progress, Session)) {
  case progress {
    Finished(_) | Performed(..) -> system.Done(#(progress, session))
    Referenced(reference:, location:, resume:) -> {
      use #(reply, references) <- system.map(execute.lookup(
        reference,
        location.origin,
        session.references,
      ))
      #(resume(reply), Session(..session, references:))
    }
  }
}

/// Run a program using the computer's effects and the policy of the session.
pub fn run(
  session: Session,
  program: Program,
) -> system.Effect(#(Result(Value, Failure), Session)) {
  let work = drive(start(session, program), session, on_computer(session), Nil)
  use #(result, session, Nil) <- system.map(work)
  #(result, session)
}

/// Run a program that can use references but no effects.
pub fn evaluate(
  session: Session,
  program: Program,
) -> system.Effect(#(Result(Value, Failure), Session)) {
  let none = fn(label, input, _location, acc) { unhandled(label, input, acc) }
  let work = drive(start(session, program), session, none, Nil)
  use #(result, session, Nil) <- system.map(work)
  #(result, session)
}

/// The handler used by `run`.
pub fn on_computer(session: Session) -> Handler(s) {
  fn(label, input, location: source.Location, acc) {
    let perform = fn(input) {
      case computer.cast(label, input) {
        Ok(effect) ->
          computer.extrinsic(effect, location.origin) |> system.map(Ok)
        Error(reason) -> system.Done(Error(reason))
      }
    }
    use reply <- system.map(case session.context.role {
      None -> perform(input)
      Some(_) -> {
        use action <- system.then(runtime.decide(
          session.context,
          label,
          input,
          location,
          session.references,
        ))
        case action {
          policy.Perform(input:, ..) -> perform(input)
          policy.Resume(value) -> system.Done(Ok(value))
          policy.Failed(#(reason, _, _, _)) -> system.Done(Error(reason))
          policy.Unavailable ->
            system.Done(Error(break.UnhandledEffect(label, input)))
        }
      }
    })
    #(reply, acc)
  }
}

pub fn unhandled(label, input, acc) {
  system.Done(#(Error(break.UnhandledEffect(label, input)), acc))
}

/// What a tool of an agent returns: the checked program's value or why there is none.
pub fn check_and_run(
  session: Session,
  code: String,
  handler: Handler(s),
  acc: s,
) -> system.Effect(#(Result(Value, Failure), Session, s)) {
  case parse(code) {
    Error(failure) -> {
      use failure <- system.map(check_corrected(session, code, failure))
      #(Error(failure), session, acc)
    }
    Ok(program) -> {
      use checked <- system.then(check(session, program))
      case checked {
        Error(failure) -> system.Done(#(Error(failure), session, acc))
        Ok(_) -> drive(start(session, program), session, handler, acc)
      }
    }
  }
}

/// Add the type errors that are left when the mistakes in the syntax are corrected, so that
/// both can be corrected at once.
fn check_corrected(
  session: Session,
  code: String,
  failure: Failure,
) -> system.Effect(Failure) {
  let corrected = case parser.all_from_string(code) {
    Ok(_) -> Error(Nil)
    Error(reason) -> diagnostic.correct(reason, code).1 |> option.to_result(Nil)
  }
  case
    corrected
    |> result.try(fn(code) { parse(code) |> result.replace_error(Nil) })
  {
    Error(Nil) -> system.Done(failure)
    Ok(program) -> {
      use checked <- system.map(check(session, program))
      case checked {
        Ok(_) -> failure
        Error(Failure(message:, ..)) ->
          Failure(
            ..failure,
            message: failure.message
              <> "\n\nThese are left after that is corrected:\n\n"
              <> message,
          )
      }
    }
  }
}

/// Describe a failure in one line.
pub fn summary(failure: Failure) -> String {
  let first =
    string.split(failure.message, "\n")
    |> list.find(fn(line) { string.trim(line) != "" })
    |> result.unwrap("")
  string.lowercase(string.inspect(failure.kind)) <> ": " <> first
}
