//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

import cloud/compute/box
import cloud/compute/execute
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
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
import gleam/crypto
import gleam/dict
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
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
import touch_grass/cryptography/hash
import touch_grass/decode_json
import touch_grass/fetch
import touch_grass/file_system/write_file
import touch_grass/flip
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/now
import touch_grass/random
import touch_grass/sleep
import touch_grass/source
import unixfs/mfs

pub type Error {
  // Syntax error or using unpinned references
  SyntaxError(String)
  TypeErrors(List(#(source.Location, error.Reason)))
  BoxError(box.BoxError)
  ConcurrencyCheckFailed(head: Int, cursor: Int)
  Busy
  DatabaseError(pog.QueryError)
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
  use source <- result.try(
    source.parse(code, source.Inline) |> result.map_error(SyntaxError),
  )
  let #(analysis, cached) = type_check(source, root, context)
  case infer.all_errors(analysis) {
    [] -> Ok(#(source, cached))
    errors -> Error(TypeErrors(errors))
  }
}

fn type_check(source, root, context) {
  infer.pure()
  // TODO move interface.types to a general policy approach
  |> infer.with_effects(interface.types(computer.effects()))
  |> infer.check(source)
  |> check_loop([], [], dict.new(), root, context)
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

fn relative_value(origin, location, cached) {
  use path <- result.try(
    resolve_from(origin, location) |> result.replace_error(Nil),
  )
  use module <- result.map(dict.get(cached, path))
  let cache.Module(value:, ..) = module
  value
}

// Inline code starts at the box root; imported code starts at its directory.
fn resolve_from(origin: source.Origin, path: String) {
  use base <- result.try(case origin, path {
    _, "/" <> _ | source.Inline, _ -> Ok([])
    source.Host(file), _ ->
      mfs.path(file)
      |> result.map(mfs.parent)
      |> result.replace_error(simplifile.Einval)
    // Published code has no directory for relative paths.
    source.Content(_), _ | source.Release(..), _ -> Error(simplifile.Einval)
  })
  mfs.resolve_path(base, path) |> result.replace_error(simplifile.Einval)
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

type RunSegmentResult {
  Finished(outcome: Result(String, String))
  Fetching(
    request: request.Request(BitArray),
    env: state.Env(source.Location),
    k: state.Stack(source.Location),
  )
  Sleeping(
    milliseconds: Int,
    env: state.Env(source.Location),
    k: state.Stack(source.Location),
  )
}

fn run_loop(
  return,
  root: mfs.Entry,
  context,
  cached,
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
          // In Loam there is a separate platform/computer module that implements computer.execute
          // That separation doesn't exist here so we can track output and state etc.
          let effect = computer.cast(label, input)
          case effect {
            Ok(effect) -> {
              case perform(effect, origin, root, context) {
                Resume(value:) ->
                  run_loop(block.resume(value, env, k), root, context, cached)
                ResumeWithRoot(value:, root:) ->
                  run_loop(block.resume(value, env, k), root, context, cached)
                Unimplemented -> #(
                  Finished(Error(execute.describe_debug(debug))),
                  root,
                )
                Fetch(request:) -> #(Fetching(request, env, k), root)
                Sleep(milliseconds:) -> #(Sleeping(milliseconds, env, k), root)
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
              run_loop(block.resume(value, env, k), root, context, cached)
            Error(Nil) -> #(
              Finished(Error(execute.describe_debug(debug))),
              root,
            )
          }
        _ -> #(Finished(Error(execute.describe_debug(debug))), root)
      }
  }
}

pub type Effect {
  Resume(value: state.Value(source.Location))
  ResumeWithRoot(value: state.Value(source.Location), root: mfs.Entry)
  Fetch(request: request.Request(BitArray))
  Sleep(milliseconds: Int)
  Unimplemented
}

// TODO add in history inline effects
fn perform(effect: computer.Effect, from, root, context) {
  case effect {
    computer.AppendFile(_) -> Unimplemented
    computer.CreateKey(_) -> Unimplemented
    computer.Cwd -> cwd()
    computer.DecodeJson(bytes) -> decode_json(bytes)
    computer.DeleteFile(path: _) -> Unimplemented
    computer.Env(name: _) -> Unimplemented
    // Should this terminal have an exit code?
    computer.Exit(status: _) -> Unimplemented
    computer.EygParse(source: _) -> Unimplemented
    computer.Fetch(request) -> Fetch(request:)
    computer.Flip -> flip()
    computer.Hash(input) -> hash(input)
    computer.MakeDirectory(path: _) -> Unimplemented
    computer.Now -> now()
    computer.Random(input) -> random(input)
    computer.ReadDirectory(path: _) -> Unimplemented
    computer.ReadFile(_) -> Unimplemented
    computer.Sign(_) -> Unimplemented
    computer.Sleep(milliseconds) -> sleep(milliseconds)
    computer.StandardError(_) -> Unimplemented
    computer.StandardIn -> Unimplemented
    computer.StandardOut(_) -> Unimplemented
    computer.WriteFile(input) -> write_file(input, from, root, context)
  }
}

fn cwd() {
  Resume(v.ok(v.String("/")))
}

fn decode_json(bytes) {
  Resume(decode_json.sync(bytes))
}

fn flip() {
  Resume(flip.encode(flip.sync()))
}

fn hash(input) {
  let hash.Input(algorithm: hash.Sha256, bytes:) = input
  Resume(hash.encode(crypto.hash(crypto.Sha256, bytes)))
}

fn now() {
  Resume(now.encode(now.sync()))
}

fn random(max) {
  Resume(random.encode(random.sync(max)))
}

fn sleep(milliseconds) {
  Sleep(milliseconds:)
}

/// All file operations take an mfs.Entry, not Option.
/// The caller is expected to check if any changes occurs,
/// therefore returning an empty directory for a box which has never had a file operation won't write file system events.
fn write_file(input, from, root: mfs.Entry, context: storage.Context) {
  let write_file.Input(path:, contents:) = input
  let write = {
    use path <- mfs.try(resolve_from(from, path))
    mfs.write(root, path, contents)
  }
  case storage.run(context, write) {
    Ok(Ok(root)) -> ResumeWithRoot(write_file.encode(Ok(Nil)), root)
    // In error resume without root as no change to root.
    // A single resume with root is probably simpler
    Ok(Error(reason)) ->
      Resume(write_file.encode(Error(simplifile.describe_error(reason))))
    Error(_) -> panic as "blob store failing"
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
  Fetched(
    task: process.Pid,
    result: Result(response.Response(BitArray), String),
  )
  Slept(task: process.Pid)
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
  let assert Ok(worker) = get_worker(registry, context, hub, terminal_id)
  process.call(worker, 5000, SubmitCode(_, cursor, code))
}

pub fn halt(registry, context, hub, terminal_id) {
  let assert Ok(worker) = get_worker(registry, context, hub, terminal_id)
  process.call(worker, 5000, Halt)
}

// Reki links to children and will shut them down if reki shuts them down
fn get_worker(registry, context, hub, terminal_id) {
  reki.lookup_or_start(registry, terminal_id, fn(terminal_id) {
    start_worker(InitArgs(terminal_id:), context, hub)
  })
}

// Internal worker process

pub type Worker {
  Worker(
    self: process.Subject(Message),
    id: String,
    box_id: String,
    previous: Int,
    task: Option(Task),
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
  case storage.terminal_history(context, terminal_id) {
    Ok(history) -> {
      let #(box_id, #(previous, _working)) = replay(history)
      let state =
        Worker(
          self:,
          id: terminal_id,
          box_id:,
          previous:,
          task: None,
          context:,
          hub:,
        )
      Ok(actor.initialised(state) |> actor.returning(self))
    }
    Error(_) -> Error("unable to fetch history")
  }
}

// TODO make private
pub fn replay(history) {
  case history {
    [#(seq, terminals.Attached(box_id:)), ..rest] -> #(
      box_id,
      do_replay(rest, seq, False),
    )
    _ -> panic as "first event should always be attached"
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
            terminals.Fetch(_) | terminals.Sleep(_) -> True
            terminals.Concluded(_) -> False
          }
        // CheckpointCommitted is busy because the next task is an external action for Fetch and Sleep
        // Fetched and Slept are busy because work is continuing.
        terminals.Fetched(..) | terminals.Slept(..) -> True
        terminals.Halted -> False
      }
      do_replay(rest, seq, working)
    }
    [] -> #(seq, working)
  }
}

fn handle(state: Worker, message: Message) -> actor.Next(Worker, a) {
  let Worker(id: terminal_id, box_id:, previous:, task:, context:, ..) = state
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
        // storage accepts an org bound context, maybe it should be moved to org/tenant as a name not storage
        use row <- result.try(
          data.append_terminal_event(
            context.conn,
            context.organisation,
            event,
            terminal_id,
            Some(previous),
          )
          |> result.map_error(DatabaseError),
        )
        Ok(#(source, head, cached, row))
      }
      // Can end in a bad

      let state = case result {
        Ok(#(source, head, cached, row)) -> {
          process.send(reply, Ok(row.seq))
          run_segment(block.execute(source, []), state, row.seq, head, cached)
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
    Fetched(pid, result) -> {
      case task {
        Some(Task(task, env, k, cached)) if pid == task -> {
          let assert Ok(head) = box.head(context, box_id)
          let #(base, _, _) = head

          let event = terminals.Fetched(base:, result:)
          let assert Ok(row) =
            data.append_terminal_event(
              context.conn,
              context.organisation,
              event,
              terminal_id,
              Some(previous),
            )
          block.resume(fetch.encode(result), env, k)
          |> run_segment(state, row.seq, head, cached)
          |> actor.continue
        }
        _ -> actor.continue(state)
      }
    }
    Slept(pid) -> {
      case task {
        Some(Task(task, env, k, cached)) if pid == task -> {
          let assert Ok(head) = box.head(context, box_id)
          let #(base, _, _) = head

          let event = terminals.Slept(base:)
          let assert Ok(row) =
            data.append_terminal_event(
              context.conn,
              context.organisation,
              event,
              terminal_id,
              Some(previous),
            )
          block.resume(sleep.encode(Nil), env, k)
          |> run_segment(state, row.seq, head, cached)
          |> actor.continue
        }
        _ -> actor.continue(state)
      }
    }
    Halt(reply:) -> {
      // Halted doesn't need a base as there is no further working
      let event = terminals.Halted
      let assert Ok(row) =
        data.append_terminal_event(
          context.conn,
          context.organisation,
          event,
          terminal_id,
          Some(previous),
        )
      let state = Worker(..state, task: None, previous: row.seq)
      process.send(reply, Status(working: False, head: state.previous))
      actor.continue(state)
    }
  }
}

fn run_segment(step, state: Worker, previous, head, cached) {
  let Worker(id: terminal_id, context:, hub:, box_id:, self:, ..) = state
  let #(base, base_cid, root) = head
  let #(result, updated) = run_loop(step, root, context, cached)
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
    Fetching(request:, ..) -> terminals.Fetch(request)
    Sleeping(milliseconds:, ..) -> terminals.Sleep(milliseconds)
  }
  let event = terminals.CheckpointCommitted(root:, merged:, next:)
  case
    data.append_terminal_event(
      context.conn,
      context.organisation,
      event,
      terminal_id,
      Some(previous),
    )
  {
    Ok(row) -> {
      let task = case result {
        Finished(_) -> None
        Fetching(request:, env:, k:) -> {
          let pid =
            process.spawn(fn() {
              let result =
                httpc.send_bits(request) |> result.map_error(string.inspect)
              process.send(self, Fetched(task: process.self(), result:))
            })
          Some(Task(pid, env, k, cached))
        }
        Sleeping(milliseconds:, env:, k:) -> {
          let pid =
            process.spawn(fn() {
              process.send_after(
                self,
                milliseconds,
                Slept(task: process.self()),
              )
            })
          Some(Task(pid, env, k, cached))
        }
      }
      Worker(..state, previous: row.seq, task:)
    }
    Error(reason) -> {
      io.println_error(string.inspect(reason))
      Worker(..state, previous:, task: None)
    }
  }
}
