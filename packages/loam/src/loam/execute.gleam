//// Evaluate EYG with the computer harness and resolve imports through Loam effects.

import eyg/hub/cache.{type Cache}
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import eyg/parser/location
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import loam/hub_store
import loam/platform/computer
import loam/source as source_io
import loam/system
import multiformats/cid/v1
import ogre/origin
import touch_grass/source

pub type Module =
  cache.Module(source.Location)

pub type Value =
  state.Value(source.Location)

pub type Scope =
  state.Scope(source.Location)

pub type Env =
  state.Env(source.Location)

pub type Stack =
  state.Stack(source.Location)

pub type Reason =
  state.Reason(source.Location)

pub type Debug =
  state.Debug(source.Location)

pub type State {
  State(
    origin: origin.Origin,
    cache: Cache(source.Location),
    store: Option(String),
  )
}

pub fn block(source: ir.Node(source.Location), scope, state) {
  use #(result, state, _) <- system.map(
    traced_block(source, scope, state, [], fn(records, _, _, _) { records }),
  )
  #(result, state)
}

/// Also return each EYG effect performed, its label, input and reply, in order.
pub fn block_recorded(source: ir.Node(source.Location), scope, state) {
  traced_block(source, scope, state, [], fn(records, label, input, reply) {
    [#(label, input, reply), ..records]
  })
  |> system.map(fn(res) { #(res.0, res.1, list.reverse(res.2)) })
}

fn traced_block(
  source: ir.Node(source.Location),
  scope,
  state,
  records,
  record,
) {
  system.span(
    "eyg.eval",
    trace_attributes(source.1.origin),
    fn() {
      drive(
        evaluation.await(block.execute(source, scope)),
        state,
        block.resume,
        records,
        record,
      )
    },
    fn(output) {
      case output.0 {
        Ok(_) -> None
        Error(#(reason, _, _, _)) -> Some(simple_debug.describe(reason))
      }
    },
  )
}

/// Rebuild a failed reason back into full debug information
pub fn try_await(
  result: system.Effect(#(Result(t, Reason), State)),
  meta: source.Location,
  env: Env,
  k: Stack,
  then: fn(t, State) -> system.Effect(#(Result(r, Debug), State)),
) -> system.Effect(#(Result(r, Debug), State)) {
  use #(result, state) <- system.then(result)
  case result {
    Ok(value) -> then(value, state)
    Error(reason) -> system.Done(#(Error(#(reason, meta, env, k)), state))
  }
}

pub fn loop(
  return: evaluation.Evaluation(a, b, source.Location),
  state: State,
  resume_interpreter: fn(Value, Env, Stack) -> Result(b, Debug),
) -> system.Effect(#(a, State)) {
  drive(return, state, resume_interpreter, [], fn(records, _, _, _) { records })
  |> system.map(fn(res) { #(res.0, res.1) })
}

fn drive(
  return: evaluation.Evaluation(a, b, source.Location),
  state: State,
  resume_interpreter,
  records,
  record,
) {
  case return {
    evaluation.Done(return) -> system.Done(#(return, state, records))
    evaluation.Conclude(#(reason, meta, env, k), resume) -> {
      use #(outcome, state, records) <- system.then(case reason {
        break.UnhandledEffect(label, lift) ->
          case computer.cast(label, lift) {
            Ok(effect) -> {
              use value <- system.map(traced_effect(label, effect, meta.origin))
              #(
                evaluation.then(
                  evaluation.await(resume_interpreter(value, env, k)),
                  resume,
                ),
                state,
                record(records, label, lift, value),
              )
            }

            Error(reason) ->
              system.Done(#(
                resume(Error(#(reason, meta, env, k))),
                state,
                records,
              ))
          }
        break.UndefinedReference(reference) -> {
          use #(result, state) <- system.map(lookup(
            reference,
            meta.origin,
            state,
          ))
          case result {
            Ok(value) -> #(
              evaluation.then(
                evaluation.await(resume_interpreter(value, env, k)),
                resume,
              ),
              state,
              records,
            )
            Error(reason) -> #(
              resume(Error(#(reason, meta, env, k))),
              state,
              records,
            )
          }
        }

        _ ->
          system.Done(#(resume(Error(#(reason, meta, env, k))), state, records))
      })
      drive(outcome, state, resume_interpreter, records, record)
    }
  }
}

/// Shared by ordinary execution and profiling so effect status and timing agree.
pub fn traced_effect(label, effect, origin) {
  system.span(
    "eyg.effect." <> label,
    [#("eyg.profile.kind", "effect"), ..trace_attributes(origin)],
    fn() { computer.extrinsic(effect, origin) },
    fn(value) {
      case value {
        v.Tagged("Error", reason) -> Some(simple_debug.inspect(reason))
        _ -> None
      }
    },
  )
}

fn trace_attributes(origin: source.Origin) -> List(#(String, String)) {
  let label = case origin {
    source.Host(path) -> path
    _ -> source.origin_label(origin, "")
  }
  [#("eyg.source", label)]
}

fn update(state: State) -> system.Effect(State) {
  let #(cache, effects) = cache.flush(state.cache)
  case effects {
    [] -> system.Done(State(..state, cache:))
    _ -> {
      use applicable <- system.then(
        system.traverse(effects, do_effect(_, state)),
      )
      let cache = list.fold(applicable, cache, apply)
      update(State(..state, cache:))
    }
  }
}

fn do_effect(
  action: cache.Action,
  state: State,
) -> system.Effect(cache.ActionCompleted) {
  case state.store {
    Some(store) -> hub_store.compute(action, state.origin, store)
    None ->
      cache.compute(
        action,
        state.origin,
        fn(request) { system.Fetch(request, _) },
        fn(algorithm, bytes) { system.Hash(algorithm, bytes, _) },
      )(system.Done)
  }
}

/// Send queued cache actions without waiting for all of them to complete.
pub fn flush(
  state: State,
  wrap: fn(cache.ActionCompleted) -> message,
) -> #(State, List(system.Effect(message))) {
  let #(cache, actions) = cache.flush(state.cache)
  let effects =
    list.map(actions, fn(action) { system.map(do_effect(action, state), wrap) })
  #(State(..state, cache:), effects)
}

pub fn apply(
  cache: Cache(source.Location),
  update: cache.ActionCompleted,
) -> Cache(source.Location) {
  case update {
    cache.FetchModuleCompleted(cid, _) -> {
      let #(cache, _done) =
        cache.update(cache, update, fn(_) {
          source.Location(source.Content(cid), source.Json)
        })
      cache
    }
    cache.PullPackagesCompleted(result) -> {
      let #(cache, _done) = cache.pull_packages_completed(cache, result)
      cache
    }
  }
}

/// lookup a reference from the hub. 
/// 
/// This function returns an effect that is complete when all lookups are done.
/// A new state is returned as references can have further dependencies
pub fn lookup(
  reference: ir.Reference,
  origin: source.Origin,
  state: State,
) -> system.Effect(#(Result(Value, Reason), State)) {
  case reference {
    ir.Content(cid) -> take_value(lookup_reference(cid, state))
    ir.Package(package) -> take_value(lookup_package(package, state))
    ir.Version(package, version) ->
      take_value(lookup_version(package, version, state))
    ir.Pinned(release) -> take_value(lookup_pinned(release, state))
    ir.Relative(location:) ->
      lookup_relative(location, origin, state, lookup_at)
  }
}

fn lookup_at(reference, meta: source.Location, state) {
  lookup(reference, meta.origin, state)
}

pub fn take_type(in: system.Effect(#(Result(Module, _), State)), errors) {
  use #(result, state) <- system.map(in)
  #(
    result.map(result, fn(module) { module.type_ }) |> result.replace_error(Nil),
    state,
    errors,
  )
}

fn take_value(in: system.Effect(#(Result(Module, _), _))) {
  use #(result, state) <- system.map(in)
  #(result.map(result, fn(module) { module.value }), state)
}

pub fn lookup_reference(
  cid: v1.Cid,
  state: State,
) -> system.Effect(#(Result(Module, Reason), State)) {
  // A pulled release does not fetch its module, so ask for the one being read.
  let cache = cache.fetch(state.cache, cid)
  use state <- system.map(update(State(..state, cache:)))
  let result = case cache.module(state.cache, cid) {
    cache.Available(module) -> Ok(module)
    cache.Unavailable(reason) -> Error(reason)
    cache.Unknown -> {
      // The module itself may have been fetched successfully; this branch
      // also fires when one of its dependencies couldn't be resolved. We
      // can't yet say *which* dep is missing, but we can keep the user
      // from chasing the wrong CID.
      abort(
        "failed to load module #"
        <> v1.to_string(cid)
        <> " (the module itself or one of its dependencies could not be fetched from "
        <> "$EYG_ORIGIN)",
      )
      |> Error()
    }
  }
  #(result, state)
}

pub fn lookup_package(
  package: String,
  state: State,
) -> system.Effect(#(Result(Module, Reason), State)) {
  use state <- system.then(pulled(state, cache.package(state.cache, package)))
  case cache.package(state.cache, package) {
    Ok(cache.Entry(module:, ..)) -> lookup_reference(module, state)
    Error(Nil) ->
      system.Done(#(Error(break.UndefinedReference(ir.Package(package))), state))
  }
}

pub fn lookup_version(
  package: String,
  version: Int,
  state: State,
) -> system.Effect(#(Result(Module, Reason), State)) {
  use state <- system.then(pulled(
    state,
    cache.unbound_release(state.cache, package, version),
  ))
  case cache.unbound_release(state.cache, package, version) {
    Ok(module) -> lookup_reference(module, state)
    Error(Nil) ->
      system.Done(#(
        Error(break.UndefinedReference(ir.Version(package, version))),
        state,
      ))
  }
}

/// The latest release of a package, pulling the package index when the package is unknown.
/// The module is not fetched.
pub fn latest_release(
  package: String,
  state: State,
) -> system.Effect(#(Result(ir.Release, Nil), State)) {
  use state <- system.map(pulled(state, cache.package(state.cache, package)))
  let release = {
    use cache.Entry(version:, module:, ..) <- result.map(cache.package(
      state.cache,
      package,
    ))
    ir.Release(package:, version:, module:)
  }
  #(release, state)
}

/// The module of a package version, pulling the package index when the version is unknown.
pub fn version_module(
  package: String,
  version: Int,
  state: State,
) -> system.Effect(#(Result(v1.Cid, Nil), State)) {
  use state <- system.map(pulled(
    state,
    cache.unbound_release(state.cache, package, version),
  ))
  #(cache.unbound_release(state.cache, package, version), state)
}

fn pulled(state: State, known: Result(a, Nil)) -> system.Effect(State) {
  case known {
    Ok(_) -> system.Done(state)
    Error(Nil) -> update(State(..state, cache: cache.pull(state.cache)))
  }
}

pub fn lookup_pinned(
  release: ir.Release,
  state: State,
) -> system.Effect(#(Result(Module, Reason), State)) {
  use state <- system.then(pulled(
    state,
    cache.unbound_release(state.cache, release.package, release.version),
  ))

  case cache.release(state.cache, release) {
    cache.Available(resolved) -> lookup_reference(resolved, state)
    cache.Unknown ->
      system.Done(#(
        Error(abort("module not found for package: @" <> release.package)),
        state,
      ))
    cache.Unavailable(Nil) ->
      system.Done(#(Error(break.UndefinedReference(ir.Pinned(release:))), state))
  }
}

// used to handle cases where the runtime aborts the program
fn abort(reason: String) -> break.Reason(m, c) {
  break.UnhandledEffect("Abort", v.String(reason))
}

/// Evaluate a file module, using the supplied lookup for its dependencies.
pub fn lookup_relative(
  location: String,
  origin: source.Origin,
  state: State,
  lookup: fn(ir.Reference, source.Location, State) ->
    system.Effect(#(Result(Value, Reason), State)),
) -> system.Effect(#(Result(Value, Reason), State)) {
  use resolved <- system.then(source_io.resolve_filepath(origin, location))

  case resolved {
    Ok(path) -> {
      use code <- system.then(system.read_file(path))
      case code {
        Ok(code) ->
          case source.parse(code, source.Host(path:)) {
            Ok(source) -> {
              use #(result, state) <- system.then(pure_loop_with_lookup(
                expression.execute(source, []),
                state,
                lookup,
              ))
              case result {
                Ok(value) -> system.Done(#(Ok(value), state))
                Error(#(reason, _, _, _)) ->
                  system.Done(#(Error(reason), state))
              }
            }
            Error(reason) ->
              system.Done(#(
                Error(abort(
                  "failed to parse source from location: "
                  <> location
                  <> " "
                  <> string.replace(reason, "\n", " "),
                )),
                state,
              ))
          }
        Error(_reason) ->
          system.Done(#(
            Error(abort("failed to read module from location: " <> location)),
            state,
          ))
      }
    }
    Error(_) ->
      system.Done(#(
        Error(break.UndefinedReference(ir.Relative(location:))),
        state,
      ))
  }
}

/// Drive a composed policy decision without granting host effects to the gate.
pub fn pure_evaluation(
  work: evaluation.Evaluation(a, Value, source.Location),
  state: State,
) {
  case work {
    evaluation.Done(answer) -> system.Done(#(answer, state))
    evaluation.Conclude(debug, resume) -> {
      use #(outcome, state) <- system.then(pure_loop(Error(debug), state))
      pure_evaluation(resume(outcome), state)
    }
  }
}

pub fn pure_loop(
  return: Result(Value, Debug),
  state: State,
) -> system.Effect(#(Result(Value, Debug), State)) {
  pure_loop_with_lookup(return, state, lookup_at)
}

fn pure_loop_with_lookup(
  return: Result(Value, Debug),
  state: State,
  lookup: fn(ir.Reference, source.Location, State) ->
    system.Effect(#(Result(Value, Reason), State)),
) -> system.Effect(#(Result(Value, Debug), State)) {
  case return {
    Ok(return) -> system.Done(#(Ok(return), state))
    Error(#(reason, meta, env, k)) ->
      case reason {
        break.UndefinedReference(reference) -> {
          use value, state <- try_await(
            lookup(reference, meta, state),
            meta,
            env,
            k,
          )
          pure_loop_with_lookup(expression.resume(value, env, k), state, lookup)
        }
        _ -> system.Done(#(Error(#(reason, meta, env, k)), state))
      }
  }
}

/// One frame of the runtime stack trace - the failing expression's
/// meta (with `arg: None`) plus every closure or continuation call recorded by a
/// Trace frame on the continuation stack (with `arg: Some(value)`).
pub type Frame {
  Frame(location: source.Location, arg: Option(Value))
}

/// Render a runtime error as a stack trace.
///
/// Collects the failing expression's meta plus every `Trace` frame on
/// the continuation stack and renders one line per frame innermost
/// first. The deepest frame whose origin is a user-code origin (i.e.
/// not `Content` or `Release`) is marked with `→` and shown with a
/// source snippet + caret; other frames are summarised as
/// `in <label>:<line> (<arg value>)`.
pub fn render_error(
  reason: Reason,
  location: source.Location,
  stack: Stack,
  cwd: String,
) -> String {
  let frames = [Frame(location, None), ..collect_traces(stack, [])]
  let description = simple_debug.describe(reason)
  let hint = simple_debug.hint(reason)
  let header = ["error: " <> description, "hint: " <> hint]
  let focus = find_focus(frames, 0)
  // echo focus
  // let frames = list.drop(frames, focus |> option.unwrap(0))
  // let frames = list.take(frames, 3)
  // echo "here"
  let trace_lines = render_frames(frames, focus, 0, cwd, [])
  case trace_lines {
    [] -> string.join(header, "\n")
    _ -> string.join(list.append(header, ["", ..trace_lines]), "\n")
  }
}

fn collect_traces(stack: Stack, acc: List(Frame)) -> List(Frame) {
  case stack {
    state.Empty -> list.reverse(acc)
    state.Stack(state.Trace(arg, _), meta, rest) ->
      collect_traces(rest, [Frame(meta, Some(arg)), ..acc])
    state.Stack(_, _, rest) -> collect_traces(rest, acc)
  }
}

/// Index of the deepest frame written by the user (i.e. backed by a
/// file, the REPL, inline code, or stdin).
fn find_focus(frames: List(Frame), i: Int) -> Option(Int) {
  case frames {
    [] -> None
    [Frame(source.Location(origin, _), _), ..rest] ->
      case origin {
        source.Content(_) | source.Release(..) -> find_focus(rest, i + 1)
        _ -> Some(i)
      }
  }
}

fn render_frames(
  frames: List(Frame),
  focus: Option(Int),
  i: Int,
  cwd: String,
  acc: List(String),
) -> List(String) {
  case frames {
    [] -> list.reverse(acc)
    [frame, ..rest] -> {
      let is_focus = focus == Some(i)
      let lines = render_frame(frame, is_focus, cwd)
      render_frames(
        rest,
        focus,
        i + 1,
        cwd,
        list.fold(lines, acc, fn(acc, line) { [line, ..acc] }),
      )
    }
  }
}

fn render_frame(frame: Frame, is_focus: Bool, cwd: String) -> List(String) {
  let Frame(source.Location(origin, source), arg) = frame
  let label = source.origin_label(origin, cwd)
  let prefix = case is_focus {
    True -> "→ in "
    False -> "  in "
  }
  let suffix = case arg {
    Some(value) -> " (" <> simple_debug.inspect(value) <> ")"
    None -> ""
  }
  case source {
    source.Text(code:, span:) -> {
      let #(start, _) = span
      let line_no = source.line_at(code, start)
      let header = case line_no {
        0 -> prefix <> label <> suffix
        n -> prefix <> label <> ":" <> int.to_string(n) <> suffix
      }
      case is_focus {
        True -> [header, ..location.source_context(code, span)]
        False -> [header]
      }
    }
    source.Json ->
      case is_focus {
        True -> [prefix <> label <> " (no source)" <> suffix]
        False -> [prefix <> label <> suffix]
      }
  }
}
