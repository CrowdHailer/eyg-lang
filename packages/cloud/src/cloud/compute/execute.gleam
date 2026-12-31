//// Execute EYG code on the cloud platform. This module drives interpreter
//// continuations and performs their effects directly on the BEAM.

import cloud/beam/box_session
import cloud/compute/effects
import cloud/compute/platform
import cloud/storage/blobs
import cloud/system
import cloud/wasm
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/debug as type_debug
import eyg/analysis/type_/binding/error
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/builtin
import eyg/interpreter/evaluation
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/crypto
import gleam/dict.{type Dict}
import gleam/erlang/process
import gleam/httpc
import gleam/int
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import ogre/origin
import overlay/agent
import simplifile
import touch_grass/cryptography/hash
import touch_grass/decode_json
import touch_grass/env
import touch_grass/exec
import touch_grass/fetch
import touch_grass/file_system/append_file
import touch_grass/file_system/delete_file
import touch_grass/file_system/make_directory
import touch_grass/file_system/read_file
import touch_grass/file_system/write_file
import touch_grass/flip
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/now
import touch_grass/policy
import touch_grass/random
import touch_grass/sleep
import touch_grass/source
import touch_grass/standard_error
import touch_grass/standard_out
import touch_grass/wasi_exec
import unixfs/mfs

pub type Output {
  StandardOut(String)
  StandardError(String)
}

pub type State {
  State(
    origin: origin.Origin,
    cache: cache.Cache(source.Location),
    secrets: Dict(String, String),
    blobs: blobs.Store,
  )
}

pub type Policy =
  policy.Policy(effects.Effect, source.Location)

/// A checked copy of the built-in Cloud policy shared by all execution paths.
pub fn default_policy(state: State) -> Result(#(Policy, State), String) {
  use code <- result.try(
    simplifile.read("policy.eyg") |> result.map_error(simplifile.describe_error),
  )
  let #(policy, state) = load_policy(code, source.Host("policy.eyg"), state)
  result.map(policy, fn(policy) { #(policy, state) })
}

pub fn load_policy(
  code: String,
  origin: source.Origin,
  state: State,
) -> #(Result(Policy, String), State) {
  let template = effects.policy_spec()
  case source.parse(code, origin) {
    Error(reason) -> #(Error(reason), state)
    Ok(source) -> {
      let #(analysis, state) = check_loop(policy.check(source, template), state)
      case infer.all_errors(analysis) {
        [] -> pure(policy.prepare_source(source, template), state)
        errors -> #(Error(type_errors(errors)), state)
      }
    }
  }
}

fn type_errors(errors: List(#(source.Location, error.Reason))) {
  errors
  |> list.map(fn(error) { type_debug.render_reason(error.1) })
  |> string.join("\n")
}

fn check_loop(step, state: State) {
  case step {
    infer.Done(analysis) -> #(analysis, state)
    infer.Lookup(reference, resume) -> {
      let #(type_, state) = lookup_type(reference, state)
      check_loop(resume(result.replace_error(type_, Nil)), state)
    }
  }
}

pub fn run(
  code: String,
  state: State,
  policy: Policy,
  root: mfs.Entry,
  emit: fn(Output) -> Nil,
) -> #(Result(String, String), State, mfs.Entry, List(String)) {
  use send <- box_session.with_session
  let #(outcome, state, root, output) =
    run_tool(code, state, policy, root, emit, send)
  #(
    result.map(outcome, fn(value) {
      value |> option.map(agent.inspect_result) |> option.unwrap("")
    }),
    state,
    root,
    output,
  )
}

/// Fresh EYG scope per tool call, with one browser shared for the agent turn.
pub fn run_tool(code, state, policy, root, emit, send) {
  case source.parse(code, source.Inline) {
    Error(reason) -> #(Error(reason), state, root, [])
    Ok(source) ->
      drive(block.execute(source, []), state, policy, root, emit, send)
  }
}

/// Run a checked automation through the same policy-gated loop as other code.
pub fn call(function, input, state: State, policy: Policy, root, emit) {
  let #(outcome, state, root) =
    call_value(function, input, state, policy, root, emit)
  #(result.replace(outcome, Nil), state, root)
}

/// Preserve the result of a trigger while applying the normal effect policy.
pub fn call_value(function, input, state: State, policy: Policy, root, emit) {
  use send <- box_session.with_session
  let returned =
    block.call(
      function,
      [#(input, source.Location(source.Inline, source.Json))],
      builtin.default([]),
    )
  let #(outcome, state, root, _) =
    drive(returned, state, policy, root, emit, send)
  #(result.map(outcome, option.unwrap(_, v.unit())), state, root)
}

fn drive(returned, state, policy, root, emit, send) {
  let harness = policy.interfaces(policy)
  outer_loop(
    policy.apply_policy(evaluation.await(returned), policy, "/")
      |> evaluation.map(result.map_error(_, describe_debug))
      |> evaluation.map(result.map(_, fn(pair) { pair.0 })),
    state,
    root,
    fn(label, input, meta, state, root) {
      case interface.cast(harness, label, input) {
        Ok(effects.Computer(effect)) ->
          perform_effect(effect, label, state, root, emit)
        Ok(effects.SpawnWasm(input, window)) -> {
          let response = {
            use _ <- result.try(effects.authorize_spawn(
              policy,
              input,
              window,
              meta,
            ))
            let check = check_file(policy, state, meta)
            send(box_session.SpawnWasm(state.blobs, root, input, check, window))
          }
          #(Ok(effects.session_result(response)), root)
        }
        Ok(effects.Browser(_) as action)
        | Ok(effects.Screen(_) as action)
        | Ok(effects.Process(_) as action) -> {
          let response = effects.session_request(action) |> result.try(send)
          #(Ok(effects.session_result(response)), root)
        }
        Ok(effects.WasiExec(input)) -> {
          let check = check_file(policy, state, meta)
          case
            wasm.run(state.blobs, root, input, wasi_exec.default_limits, check)
          {
            Ok(#(outcome, root)) -> #(Ok(wasi_exec.encode(outcome)), root)
            Error(reason) -> #(Error(reason), root)
          }
        }
        Error(reason) -> #(Error(describe_reason(reason)), root)
      }
    },
    [],
  )
}

fn outer_loop(returned, state: State, context, perform, output) {
  case returned {
    evaluation.Done(outcome) -> #(outcome, state, context, output)
    evaluation.Conclude(#(reason, meta, env, k) as debug, resume) -> {
      let #(outcome, state, context, output) = case reason {
        break.UnhandledEffect(label, input) -> {
          let #(outcome, context) = perform(label, input, meta, state, context)
          let output = case label, input, outcome {
            "StandardOut", v.String(text), Ok(_)
            | "StandardError", v.String(text), Ok(_)
            -> [text, ..output]
            _, _, _ -> output
          }
          #(outcome, state, context, output)
        }
        break.UndefinedReference(reference) -> {
          let #(value, state) = lookup_value(reference, state)
          #(value, state, context, output)
        }
        _ -> #(Error(describe_debug(debug)), state, context, output)
      }
      case outcome {
        Ok(value) ->
          outer_loop(
            evaluation.then(
              evaluation.await(expression.resume(value, env, k)),
              resume,
            ),
            state,
            context,
            perform,
            output,
          )
        Error(reason) -> #(Error(reason), state, context, output)
      }
    }
  }
}

/// Drive an evaluation with reference resolution, rejecting host effects.
pub fn pure(returned, state: State) {
  let #(outcome, state, _, _) =
    outer_loop(
      returned,
      state,
      Nil,
      fn(label, _, _, _, _) {
        #(Error(describe_reason(break.UnhandledEffect(label, v.unit()))), Nil)
      },
      [],
    )
  #(outcome, state)
}

fn perform_effect(effect, label, state: State, root, emit) {
  case effect {
    computer.StandardOut(text) -> {
      emit(StandardOut(text))
      #(Ok(standard_out.encode(Nil)), root)
    }
    computer.StandardError(text) -> {
      emit(StandardError(text))
      #(Ok(standard_error.encode(Nil)), root)
    }
    computer.AppendFile(input) ->
      at_path(input.path, mfs.append(root, _, input.contents))
      |> change(state, root, append_file.encode)
    computer.Cwd -> #(cwd(), root)
    computer.DecodeJson(bytes) -> #(decode_json(bytes), root)
    computer.DeleteFile(path) ->
      at_path(path, mfs.delete(root, _))
      |> change(state, root, delete_file.encode)
    computer.Env(name:) -> #(get_env(name, state.secrets), root)
    computer.Exec(_) -> #(Ok(exec.encode(Error("Exec is unavailable"))), root)
    computer.Fetch(request) -> #(fetch(request), root)
    computer.Flip -> #(flip(), root)
    computer.Hash(input) -> #(hash(input), root)
    computer.MakeDirectory(path) ->
      at_path(path, mfs.make_directory_all(root, _))
      |> change(state, root, make_directory.encode)
    computer.Now -> #(now(), root)
    computer.Random(max) -> #(random(max), root)
    computer.ReadDirectory(path) ->
      at_path(path, mfs.read_directory(root, _))
      |> read(state, root, fn(outcome) {
        case outcome {
          Ok(links) -> v.ok(platform.encode_directory(links))
          Error(reason) -> v.error(v.String(reason))
        }
      })
    computer.ReadFile(read_file.Input(path:, offset:, limit:)) ->
      at_path(path, mfs.read_range(root, _, offset, limit))
      |> read(state, root, read_file.encode)
    computer.Sleep(milliseconds) -> #(sleep(milliseconds), root)
    computer.WriteFile(input) ->
      at_path(input.path, mfs.write(root, _, input.contents))
      |> change(state, root, write_file.encode)
    computer.CreateKey(_)
    | computer.Exit(_)
    | computer.EygParse(_)
    | computer.Sign(_)
    | computer.StandardIn -> #(Error("Unhandled effect: " <> label), root)
  }
}

/// Check a file effect of a WebAssembly module with the gate EYG code performing it would pass.
pub fn check_file(
  policy: Policy,
  state: State,
  meta: source.Location,
) -> wasm.Check {
  wasm.decide(_, fn(label, input) {
    let decide = policy.decide(policy, label, input, meta)
    let #(action, _state) = pure(evaluation.map(decide, Ok), state)
    use action <- result.try(action)
    case action {
      policy.Failed(debug) -> Error(describe_debug(debug))
      action -> Ok(action)
    }
  })
}

fn at_path(path, operation) {
  // Resolve the final effect input, which may have been rewritten by policy.
  mfs.try(
    mfs.resolve_path([], path) |> result.replace_error(simplifile.Einval),
    operation,
  )
}

// A failed file operation is a value for the program and leaves the root unchanged.
fn change(effect, state, root, encode) {
  case files(effect, state) {
    Error(reason) -> #(Error(reason), root)
    Ok(Ok(root)) -> #(Ok(encode(Ok(Nil))), root)
    Ok(Error(reason)) -> #(
      Ok(encode(Error(simplifile.describe_error(reason)))),
      root,
    )
  }
}

fn read(effect, state, root, encode) {
  case files(effect, state) {
    Error(reason) -> #(Error(reason), root)
    Ok(outcome) -> #(
      Ok(encode(result.map_error(outcome, simplifile.describe_error))),
      root,
    )
  }
}

/// Run file system effects by getting and putting blocks in the blob store.
/// Storage failures stop execution without resuming the effect. The completed
/// value may independently contain a filesystem operation error.
pub fn files(effect: mfs.Effect(a), state: State) -> Result(a, String) {
  blobs.run(state.blobs, effect)
}

fn lookup_module(
  reference: ir.Reference,
  hub: origin.Origin,
  cache: cache.Cache(source.Location),
) -> #(
  Result(cache.Module(source.Location), String),
  cache.Cache(source.Location),
) {
  let refresh = case reference {
    ir.Content(_) | ir.Relative(_) -> False
    _ -> True
  }
  let cache = case refresh {
    False -> cache
    True -> flush(cache.pull(cache), hub)
  }
  let missing = simple_debug.describe(break.UndefinedReference(reference))
  let cid = case reference {
    ir.Content(cid) -> Ok(cid)
    ir.Package(name) ->
      cache.package(cache, name) |> result.map(fn(entry) { entry.module })
    ir.Version(name, version) -> cache.unbound_release(cache, name, version)
    ir.Pinned(release) ->
      case cache.release(cache, release) {
        cache.Available(cid) -> Ok(cid)
        _ -> Error(Nil)
      }
    ir.Relative(_) -> Error(Nil)
  }
  case cid, cache.cursor_status {
    _, cache.PullFailed(reason) if refresh -> #(Error(reason), cache)
    Error(Nil), _ -> #(Error(missing), cache)
    Ok(cid), _ -> {
      let cache = flush(cache.fetch(cache, cid), hub)
      let module = case cache.get_module(cache, cid) {
        Ok(module) -> Ok(module)
        Error(cache.Failed(reason)) -> Error(reason)
        Error(cache.Invalid(reason)) -> Error(simple_debug.describe(reason))
        Error(_) -> Error(missing)
      }
      #(module, cache)
    }
  }
}

/// Resolve the type of a published module without an execution context.
pub fn resolve_type(reference: ir.Reference, hub: origin.Origin, cache) {
  let #(module, cache) = lookup_module(reference, hub, cache)
  #(result.map(module, fn(m) { m.type_ }), cache)
}

pub fn lookup_type(reference: ir.Reference, state: State) {
  let #(type_, cache) = resolve_type(reference, state.origin, state.cache)
  #(type_, State(..state, cache:))
}

pub fn lookup_value(reference: ir.Reference, state: State) {
  let #(module, cache) = lookup_module(reference, state.origin, state.cache)
  let value =
    module
    |> result.map(fn(m) { m.value })

  #(value, State(..state, cache:))
}

fn flush(
  cache: cache.Cache(source.Location),
  origin,
) -> cache.Cache(source.Location) {
  let #(cache, actions) = cache.flush(cache)
  case actions {
    [] -> cache
    _ -> {
      let cache =
        list.fold(actions, cache, fn(cache, action) {
          cache.update(cache, compute(action, origin), fn(_) {
            // TODO this should be correct based on the action
            source.Location(source.Inline, source.Json)
          }).0
        })
      flush(cache, origin)
    }
  }
}

fn compute(action, origin) {
  cache.compute(action, origin, system.fetch, system.hash)(fn(x) { x })
}

fn cwd() {
  Ok(v.ok(v.String("/")))
}

fn decode_json(bytes) {
  Ok(decode_json.sync(bytes))
}

fn get_env(name, secrets) {
  Ok(dict.get(secrets, name) |> option.from_result |> env.encode)
}

fn fetch(request) {
  httpc.send_bits(request)
  |> result.map_error(string.inspect)
  |> fetch.encode
  |> Ok
}

fn flip() {
  Ok(flip.encode(flip.sync()))
}

fn hash(input) {
  let hash.Input(algorithm: hash.Sha256, bytes:) = input
  Ok(hash.encode(crypto.hash(crypto.Sha256, bytes)))
}

fn now() {
  Ok(now.encode(now.sync()))
}

fn random(max) {
  Ok(random.encode(random.sync(max)))
}

fn sleep(milliseconds) {
  process.sleep(int.max(0, milliseconds))
  Ok(sleep.encode(Nil))
}

pub fn describe_debug(debug: state.Debug(m)) -> String {
  describe_reason(debug.0)
}

pub fn describe_reason(reason: state.Reason(_)) -> String {
  simple_debug.describe(reason)
}
