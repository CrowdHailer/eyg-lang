//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

import cloud/beam/box_session
import cloud/compute/box
import cloud/compute/effects
import cloud/compute/execute
import cloud/compute/platform
import cloud/compute/resources
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import cloud/wasm
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/error
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/expression
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/bit_array
import gleam/dict
import gleam/erlang/process
import gleam/httpc
import gleam/io
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import gleam/string
import ogre/origin
import overlay/agent
import pog
import reki
import simplifile
import touch_grass/fetch
import touch_grass/file_system/append_file
import touch_grass/interface
import touch_grass/sleep
import touch_grass/source
import touch_grass/wasi_exec
import unixfs/mfs

pub type Registry =
  reki.Registry(String, Message)

pub type Error {
  // Syntax error or using unpinned references
  SyntaxError(String)
  TypeErrors(List(#(source.Location, error.Reason)))
  BoxError(box.BoxError)
  ConcurrencyCheckFailed(head: Int, cursor: Int)
  Busy
  DatabaseError(pog.QueryError)
  WorkerNotStarted(actor.StartError)
  WorkerMissing
  WorkerTimeout
}

/// Code that is checked, ready to run.
pub type Node =
  ir.Node(source.Location)

/// Code cannot refer to packages or files yet.
/// check within a root
/// check.check_module from the mfs package assumes all the files are loaded into memory already
fn check(
  code: String,
  root: mfs.Entry,
  context: storage.Context,
) -> Result(_, Error) {
  use source <- result.try(parse_source(code))
  use cached <- result.try(check_source(source, infer.pure(), root, context))
  Ok(#(source, cached))
}

pub fn parse_source(code) {
  source.parse_block(code, source.Inline) |> result.map_error(SyntaxError)
}

/// This takes in an inferences which in the REPL is already setup with scope variables.
pub fn check_source(source, inference, root, context) {
  let inference = infer.with_effects(inference, interface.types(effects.all()))
  check_block(source, inference, root, context)
}

/// Check a block against the effects already in its inference context.
pub fn check_block(source, inference, root, context) {
  let #(analysis, cached) =
    inference
    |> infer.check_block(source)
    |> check_loop([], [], dict.new(), root, context)
  case infer.all_errors(analysis) {
    [] -> Ok(cached)
    errors -> Error(TypeErrors(errors))
  }
}

/// Cli check_loop tracks paths and imports
/// It should be resuable with the code that is checking the whole filesystem in unixfs check
/// tui/references.static_loop is also useful build on passing cache state around
fn check_loop(step, dir, visited, cached, root, context) -> #(_, _) {
  case step {
    infer.Done(analysis) -> #(analysis, cached)
    infer.Lookup(reference, resume) -> {
      // Always start at the top level in check loop
      let result = lookup_type(reference, dir, visited, cached, root, context)
      let #(type_, cached) = case result {
        Ok(#(module, cached)) -> #(Ok(module.type_), cached)
        Error(Nil) -> #(Error(Nil), cached)
      }

      check_loop(resume(type_), dir, visited, cached, root, context)
    }
  }
}

// TODO share this code with execute
fn lookup_type(reference, dir, visited, cached, root, context) {
  case reference {
    ir.Relative(location:) -> {
      use path <- result.try(
        mfs.resolve_path(dir, location) |> result.replace_error(Nil),
      )

      use Nil <- result.try(
        cycle_check(visited, path) |> result.replace_error(Nil),
      )

      case dict.get(cached, path) {
        Ok(module) -> Ok(#(module, cached))
        Error(Nil) -> load_module(path, visited, cached, root, context)
      }
    }
    _ -> Error(Nil)
  }
}

fn load_module(path, visited, cached, root, context) {
  use bytes <- result.try(case storage.run(context, mfs.read(root, path)) {
    Ok(Ok(bytes)) -> Ok(bytes)
    _ -> Error(Nil)
  })
  use code <- result.try(bit_array.to_string(bytes))
  use source <- result.try(
    source.parse_input(code, source.File(mfs.path_to_string(path)))
    |> result.replace_error(Nil),
  )
  let #(analysis, cached) =
    infer.pure()
    |> infer.check(source)
    |> check_loop(mfs.parent(path), [path, ..visited], cached, root, context)
  case infer.all_errors(analysis) {
    [] -> {
      use value <- result.try(
        pure_loop(expression.execute(source, []), cached)
        |> result.replace_error(Nil),
      )
      let module = cache.Module(value:, type_: infer.poly_type(analysis))
      let cached = dict.insert(cached, path, module)
      Ok(#(module, cached))
    }

    [_, ..] -> Error(Nil)
  }
}

fn pure_loop(return, cached) {
  case return {
    Ok(value) -> Ok(value)
    Error(
      #(
        break.UndefinedReference(ir.Relative(location:)),
        source.Location(origin, _),
        env,
        k,
      ) as debug,
    ) ->
      case relative_value(origin, location, cached) {
        Ok(value) -> pure_loop(expression.resume(value, env, k), cached)
        Error(Nil) -> Error(debug)
      }
    Error(debug) -> Error(debug)
  }
}

pub fn relative_value(origin, location, cached) {
  use path <- result.try(
    platform.resolve_from(origin, location) |> result.replace_error(Nil),
  )
  use module <- result.map(dict.get(cached, path))
  let cache.Module(value:, ..) = module
  value
}

fn cycle_check(visited, path) {
  do_cycle_check(visited, path, [])
}

fn do_cycle_check(visited, path, acc) {
  case visited {
    [] -> Ok(Nil)
    [parent, ..] if parent == path -> Error([path, ..acc])
    [parent, ..rest] -> do_cycle_check(rest, path, [parent, ..acc])
  }
}

pub type RunSegmentResult {
  Finished(outcome: Result(String, String))
  Waiting(
    action: terminals.Action,
    env: state.Env(source.Location),
    k: state.Stack(source.Location),
  )
}

fn run_loop(
  return,
  root: mfs.Entry,
  context: storage.Context,
  cached,
  runtime,
) -> #(RunSegmentResult, mfs.Entry) {
  case return {
    Ok(#(value, _scope)) -> #(
      Finished(Ok(
        value |> option.map(agent.inspect_result) |> option.unwrap(""),
      )),
      root,
    )
    Error(#(reason, source.Location(origin, _) as meta, env, k) as debug) ->
      case reason {
        break.UnhandledEffect(label, input) -> {
          case resources.dispatch(runtime, label, input, meta) {
            Ok(effect) -> {
              case effect {
                platform.Resume(value:) ->
                  run_loop(
                    block.resume(value, env, k),
                    root,
                    context,
                    cached,
                    runtime,
                  )
                platform.Unimplemented -> #(
                  Finished(Error(execute.describe_debug(debug))),
                  root,
                )
                platform.Wait(action) -> #(Waiting(action, env, k), root)
                platform.SpawnWasm(input, window) -> {
                  let request =
                    box_session.SpawnWasm(
                      context.blobs,
                      root,
                      input,
                      wasm.allow_all,
                      window,
                    )
                  #(
                    Waiting(terminals.SessionCommand(Some(request)), env, k),
                    root,
                  )
                }
                // A terminal is the owner's, so the module may use every file.
                platform.WasiExec(input) -> {
                  let #(value, root) = case
                    wasm.run(
                      context.blobs,
                      root,
                      input,
                      wasi_exec.default_limits,
                      wasm.allow_all,
                    )
                  {
                    Ok(#(outcome, root)) -> #(wasi_exec.encode(outcome), root)
                    Error(reason) -> #(wasi_exec.encode(Error(reason)), root)
                  }
                  block.resume(value, env, k)
                  |> run_loop(root, context, cached, runtime)
                }
                platform.Secret(name) ->
                  platform.secret(name, context)
                  |> result.unwrap(v.none())
                  |> block.resume(env, k)
                  |> run_loop(root, context, cached, runtime)

                platform.Mutate(action) -> {
                  let #(value, root) = case storage.run(context, action(root)) {
                    Ok(Ok(root)) -> #(append_file.encode(Ok(Nil)), root)

                    Ok(Error(reason)) -> {
                      let value =
                        append_file.encode(
                          Error(simplifile.describe_error(reason)),
                        )
                      #(value, root)
                    }
                    Error(_) -> {
                      let message = simplifile.describe_error(simplifile.Eagain)
                      #(v.error(v.String(message)), root)
                    }
                  }
                  block.resume(value, env, k)
                  |> run_loop(root, context, cached, runtime)
                }
                platform.FileSystem(query) -> {
                  case storage.run(context, query(root)) {
                    Ok(Ok(value)) -> v.ok(value)
                    Ok(Error(reason)) ->
                      append_file.encode(
                        Error(simplifile.describe_error(reason)),
                      )

                    Error(_) -> {
                      let message = simplifile.describe_error(simplifile.Eagain)
                      v.error(v.String(message))
                    }
                  }
                  |> block.resume(env, k)
                  |> run_loop(root, context, cached, runtime)
                }
              }
            }
            Error(break) -> #(
              Finished(Error(execute.describe_debug(#(break, meta, env, k)))),
              root,
            )
          }
        }
        break.UndefinedReference(ir.Relative(location:)) ->
          case relative_value(origin, location, cached) {
            Ok(value) ->
              run_loop(
                block.resume(value, env, k),
                root,
                context,
                cached,
                runtime,
              )
            Error(Nil) -> #(
              Finished(Error(execute.describe_debug(debug))),
              root,
            )
          }
        _ -> #(Finished(Error(execute.describe_debug(debug))), root)
      }
  }
}

// Worker init args
pub type InitArgs {
  InitArgs(terminal_id: String)
}

pub type Message {
  SubmitCode(
    reply: process.Subject(Result(Int, Error)),
    cursor: Int,
    code: String,
  )
  GetStatus(reply: process.Subject(Status))
  Completed(task: process.Pid, receipt: terminals.Receipt)
  Halt(reply: process.Subject(Status))
}

pub type Status {
  Status(working: Bool, head: Int)
}

pub fn start_worker(init_args, context, hub) {
  actor.new_with_initialiser(2000, init(_, context, hub, init_args))
  |> actor.on_message(handle)
  |> actor.start()
}

pub fn submit_code(registry, context, hub, terminal_id, cursor, code) {
  use worker <- result.try(get_worker(registry, context, hub, terminal_id))
  process.call(worker, 5000, SubmitCode(_, cursor, code))
}

pub fn halt(registry, context, hub, terminal_id) {
  use worker <- result.try(get_worker(registry, context, hub, terminal_id))
  Ok(process.call(worker, 5000, Halt))
}

// Reki links to children and will shut them down if reki shuts them down
fn get_worker(registry, context, hub, terminal_id) {
  reki.lookup_or_start(registry, terminal_id, fn(terminal_id) {
    start_worker(InitArgs(terminal_id:), context, hub)
  })
  |> result.map_error(WorkerNotStarted)
}

// Internal worker process

pub type Worker {
  Worker(
    self: process.Subject(Message),
    id: String,
    box_id: String,
    previous: Int,
    task: Option(Task),
    runtime: resources.Scope,
    context: storage.Context,
    hub: origin.Origin,
  )
}

pub type Task {
  Task(
    pid: process.Pid,
    env: state.Env(source.Location),
    k: state.Stack(source.Location),
    cached: dict.Dict(List(mfs.Segment), cache.Module(source.Location)),
  )
}

// Worker doesn't need reference to self
fn init(self, context, hub, init_args) {
  let InitArgs(terminal_id:) = init_args
  use history <- result.try(
    storage.terminal_history(context, terminal_id)
    |> result.replace_error("unable to fetch history"),
  )

  use #(box_id, #(previous, _working)) <- result.try(
    replay(history) |> result.replace_error("terminal not found"),
  )
  let state =
    Worker(
      self:,
      id: terminal_id,
      box_id:,
      previous:,
      task: None,
      runtime: resources.new(context, hub, box_id),
      context:,
      hub:,
    )
  Ok(actor.initialised(state) |> actor.returning(self))
}

// TODO make private
pub fn replay(history) {
  case history {
    [#(seq, terminals.Attached(box_id:)), ..rest] ->
      Ok(#(box_id, do_replay(rest, seq, False)))
    _ -> Error(Nil)
  }
}

fn do_replay(rest, seq, working) {
  case rest {
    [#(seq, event), ..rest] -> {
      let working = case event {
        terminals.Attached(..) -> False
        terminals.CodeSubmitted(..) -> True
        terminals.CheckpointCommitted(next:, ..) ->
          case next {
            terminals.Pending(_) -> True
            terminals.Concluded(_) -> False
          }
        // The interpreter still has to resume after the task completes.
        terminals.Completed(..) -> True
        terminals.Halted -> False
      }
      do_replay(rest, seq, working)
    }
    [] -> #(seq, working)
  }
}

fn record(
  state: Worker,
  event: terminals.Event,
) -> Result(Worker, pog.QueryError) {
  use row <- result.map(data.append_terminal_event(
    state.context.conn,
    state.context.organisation,
    event,
    state.id,
    Some(state.previous),
  ))
  Worker(..state, previous: row.seq)
}

fn handle(state: Worker, message: Message) -> actor.Next(Worker, a) {
  let Worker(box_id:, previous:, task:, context:, ..) = state
  case message {
    SubmitCode(reply:, cursor:, code:) -> {
      let result = {
        use Nil <- result.try(case cursor == previous {
          True -> Ok(Nil)
          False -> Error(ConcurrencyCheckFailed(head: previous, cursor:))
        })

        use Nil <- result.try(case option.is_some(task) {
          False -> Ok(Nil)
          True -> Error(Busy)
        })
        // The box can move in the background
        use head <- result.try(
          box.head(context, box_id) |> result.map_error(BoxError),
        )
        let #(base, _, root) = head

        use #(source, cached) <- result.try(check(code, root, context))

        let event = terminals.CodeSubmitted(base:, code:)
        use state <- result.try(
          record(state, event) |> result.map_error(DatabaseError),
        )
        Ok(#(source, head, cached, state))
      }

      let state = case result {
        Ok(#(source, head, cached, state)) -> {
          process.send(reply, Ok(state.previous))
          run_segment(block.execute(source, []), state, head, cached)
        }
        Error(reason) -> {
          process.send(reply, Error(reason))
          state
        }
      }
      actor.continue(state)
    }
    GetStatus(reply:) -> {
      process.send(
        reply,
        Status(working: option.is_some(task), head: state.previous),
      )
      actor.continue(state)
    }
    Completed(pid, receipt) -> {
      case task {
        Some(Task(task, env, k, cached)) if pid == task -> {
          let assert Ok(head) = box.head(context, box_id)
          let #(base, _, _) = head

          let event = terminals.Completed(base:, receipt:)
          let assert Ok(state) = record(state, event)
          let value = receipt_to_value(receipt)
          block.resume(value, env, k)
          |> run_segment(state, head, cached)
          |> actor.continue
        }
        _ -> actor.continue(state)
      }
    }
    Halt(reply:) -> {
      let assert Ok(state) = record(state, terminals.Halted)
      let state =
        Worker(..state, runtime: resources.close(state.runtime), task: None)
      process.send(reply, Status(working: False, head: state.previous))
      actor.continue(state)
    }
  }
}

pub fn receipt_to_value(
  receipt: terminals.Receipt,
) -> state.Value(source.Location) {
  case receipt {
    terminals.Fetched(result) -> fetch.encode(result)
    terminals.Slept -> sleep.encode(Nil)
    terminals.SessionResult(result) -> effects.session_result(result)
  }
}

fn run_segment(step, state: Worker, head, cached) {
  let Worker(context:, hub:, box_id:, self:, ..) = state
  let #(base, base_cid, root) = head
  let #(result, updated) = run_loop(step, root, context, cached, state.runtime)
  let #(merged, root) = case updated == root {
    True -> #(base, base_cid)
    False -> {
      let assert Ok(stored) = storage.run(context, mfs.put(updated))
      let assert Ok(new) =
        box.publish_revision(context, hub, box_id, base_cid, stored.cid, 3)
      // The checkpoint records the terminal's root before merging.
      #(Some(new.seq), Some(stored.cid))
    }
  }
  let next = case result {
    Finished(outcome) -> terminals.Concluded(outcome)
    Waiting(action:, ..) -> terminals.Pending(action)
  }
  let event = terminals.CheckpointCommitted(root:, merged:, next:)
  case record(state, event) {
    Ok(state) -> {
      let #(task, runtime) = case result {
        Finished(_) -> #(None, resources.close(state.runtime))
        Waiting(action:, env:, k:) -> {
          let #(pid, runtime) =
            run_action(action, state.runtime, self, Completed)
          #(Some(Task(pid, env, k, cached)), runtime)
        }
      }
      Worker(..state, task:, runtime:)
    }
    Error(reason) -> {
      io.println_error(string.inspect(reason))
      Worker(..state, runtime: resources.close(state.runtime), task: None)
    }
  }
}

pub fn run_action(
  action: terminals.Action,
  runtime: resources.Scope,
  worker: process.Subject(msg),
  completed: fn(process.Pid, terminals.Receipt) -> msg,
) {
  let done = fn(receipt) {
    process.send(worker, completed(process.self(), receipt))
  }
  case action {
    terminals.Fetch(request) -> {
      let pid =
        process.spawn(fn() {
          let result =
            httpc.send_bits(request) |> result.map_error(string.inspect)
          done(terminals.Fetched(result))
        })
      #(pid, runtime)
    }
    terminals.Sleep(milliseconds) -> {
      let pid =
        process.spawn(fn() {
          process.send_after(
            worker,
            milliseconds,
            completed(process.self(), terminals.Slept),
          )
        })
      #(pid, runtime)
    }
    terminals.SessionCommand(Some(request)) -> {
      let #(runtime, session) = resources.acquire(runtime)
      let pid =
        process.spawn(fn() {
          done(terminals.SessionResult(box_session.send(session, request)))
        })
      #(pid, runtime)
    }
    terminals.SessionCommand(None) -> #(
      process.spawn(fn() {
        done(terminals.SessionResult(Error("Box session closed")))
      }),
      runtime,
    )
  }
}
