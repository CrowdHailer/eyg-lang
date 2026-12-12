//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

// filesystem in touch grass should be somewhere else, maybe unixfs
import cloud/compute/box
import cloud/compute/execute
import cloud/compute/file_system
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
import filepath
import gleam/bit_array
import gleam/crypto
import gleam/dict
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/httpc
import gleam/io
import gleam/list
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
import touch_grass/file_system.{resolve_path} as _
import touch_grass/file_system/write_file
import touch_grass/flip
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/now
import touch_grass/random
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
  ContentStoreError(String)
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
  |> check_loop("/", [], dict.new(), root, context)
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
      // This path is absolute and expanded so useful as a cache key.
      use path <- result.try(resolve_path(Some(dir), location))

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
  use bytes <- result.try(
    case storage.run(context, mfs.read(root, unixfs_path_segments(path))) {
      Ok(Ok(bytes)) -> Ok(bytes)
      _ -> Error(Nil)
    },
  )
  use code <- result.try(bit_array.to_string(bytes))
  use source <- result.try(
    // Make sure to use the resolved path
    source.parse_input(code, source.File(path)) |> result.replace_error(Nil),
  )
  let #(analysis, cached) =
    infer.pure()
    |> infer.check(source)
    |> check_loop(
      // TODO replace filepath with unixfs helpers
      filepath.directory_name(path),
      [path, ..visited],
      cached,
      root,
      context,
    )
  case infer.all_errors(analysis) {
    [] -> {
      let assert Ok(value) = pure_loop(expression.execute(source, []), cached)
      let module = cache.Module(value:, type_: infer.poly_type(analysis))
      let cached = dict.insert(cached, path, module)
      Ok(#(module, cached))
    }

    [_, ..] -> Error(Nil)
  }
}

fn unixfs_path_segments(path) -> List(String) {
  // TODO remove this list.filter and split to somewhere better
  string.split(path, "/") |> list.filter(fn(part) { part != "" })
}

fn pure_loop(return, cached) {
  case return {
    Ok(value) -> Ok(value)
    Error(#(break.UndefinedReference(ir.Relative(location:)), meta, env, k)) -> {
      let source.Location(origin, _) = meta
      // NOTE this "/" works because the terminal is always running at the top level
      let dir = source.base(origin, "/")
      let assert Ok(path) = resolve_path(dir, location)
      let assert Ok(cache.Module(value:, ..)) = dict.get(cached, path)
      pure_loop(expression.resume(value, env, k), cached)
    }
    Error(debug) -> Error(debug)
  }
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
}

/// Results and errors are returned as strings
/// TODO better errors
/// run always returns an option of an mfs.Entry that is the new root.
/// The caller can check if it's changes.
/// It is always returned because writing the same content to an existing file changes nothing.
fn run(
  source: Node,
  root: mfs.Entry,
  context,
  cached,
) -> #(RunSegmentResult, mfs.Entry) {
  run_loop(block.execute(source, []), root, context, cached)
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
    Error(#(reason, meta, env, k) as debug) ->
      case reason {
        break.UnhandledEffect(label, input) -> {
          // In Loam there is a separate platform/computer module that implements computer.execute
          // That separation doesn't exist here so we can track output and state etc.
          let effect = computer.cast(label, input)
          case effect {
            Ok(effect) -> {
              let source.Location(origin, ..) = meta
              let dir = source.base(origin, "/")
              case perform(effect, dir, root, context) {
                Resume(value:) ->
                  run_loop(block.resume(value, env, k), root, context, cached)
                ResumeWithRoot(value:, root:) ->
                  run_loop(block.resume(value, env, k), root, context, cached)
                Unimplemented -> #(
                  Finished(Error(execute.describe_debug(debug))),
                  root,
                )
                Fetch(request:) -> #(Fetching(request, env, k), root)
              }
            }
            Error(break) -> #(
              Finished(Error(execute.describe_debug(#(break, meta, env, k)))),
              root,
            )
          }
        }
        break.UndefinedReference(ir.Relative(location:)) -> {
          let source.Location(origin, _) = meta
          // NOTE this "/" works because the terminal is always running at the top level
          let dir = source.base(origin, "/")
          let assert Ok(path) = resolve_path(dir, location)
          let assert Ok(cache.Module(value:, ..)) = dict.get(cached, path)
          run_loop(block.resume(value, env, k), root, context, cached)
        }
        _ -> #(Finished(Error(execute.describe_debug(debug))), root)
      }
  }
}

pub type Effect {
  Resume(value: state.Value(source.Location))
  ResumeWithRoot(value: state.Value(source.Location), root: mfs.Entry)
  Fetch(request: request.Request(BitArray))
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
    computer.Sleep(_) -> Unimplemented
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

/// All file operations take an mfs.Entry, not Option.
/// The caller is expected to check if any changes occurs,
/// therefore returning an empty directory for a box which has never had a file operation won't write file system events.
fn write_file(input, from, root: mfs.Entry, context: storage.Context) {
  let write_file.Input(path:, contents:) = input
  // TODO fix invalid paths absolutly should not crash. TODO use the type safe property testing to check this
  let assert Ok(path) = resolve_path(from, path)
  let path = unixfs_path_segments(path)
  case storage.run(context, mfs.write(root, path, contents)) {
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
    task: Option(
      #(process.Pid, state.Env(source.Location), state.Stack(source.Location)),
    ),
    context: storage.Context,
    hub: origin.Origin,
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
            terminals.Fetch(_) -> True
            terminals.Concluded(_) -> False
          }
        terminals.Fetched(..) -> True
      }
      do_replay(rest, seq, working)
    }
    [] -> #(seq, working)
  }
}

fn handle(state: Worker, message: Message) -> actor.Next(Worker, a) {
  let Worker(self:, id: terminal_id, box_id:, previous:, task:, context:, hub:) =
    state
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
        use base <- result.try(
          box.latest(context, box_id) |> result.map_error(BoxError),
        )

        use root <- result.try(
          case base {
            Some(data.Revision(root: cid, ..)) ->
              storage.run(context, mfs.get(cid))
            None -> Ok(mfs.Directory([]))
          }
          |> result.map_error(ContentStoreError),
        )
        // Result is ignored handled by the process.send(reply)
        // First event is always attached
        // TODO source should be commited as AST because that is stable
        use #(source, cached) <- result.try(check(code, root, context))

        let b = option.map(base, fn(r) { r.seq })
        let event = data.CodeSubmitted(terminal_id:, base: b, code:)
        // storage accepts an org bound context, maybe it should be moved to org/tenant as a name not storage
        use row <- result.try(
          storage.append_event(context, event, Some(previous))
          |> result.map_error(DatabaseError),
        )
        Ok(#(source, base, cached, root, row))
      }
      // Can end in a bad

      let state = case result {
        Ok(#(source, base, cached, root, row)) -> {
          process.send(reply, Ok(row.seq))
          let #(result, updated) = run(source, root, context, cached)
          // TODO this is where we create a continue function but week need to always pass around a revision
          // Outcome is saved as a string because we don't need that value going forward

          // head is the revision of the box after merge and commit, or if no change at time of last reading.
          let #(merged, root) = case updated == root {
            True -> #(
              // seq is the box after merging and committing
              option.map(base, fn(rev) { rev.seq }),
              // cid is the filesystem cid before merging
              option.map(base, fn(rev) { rev.root }),
            )
            False -> {
              let assert Ok(stored) = storage.run(context, mfs.put(updated))
              // It's correct to return stored.cid as the root is before merge
              // TODO this should return the cid
              let b = option.map(base, fn(rev) { rev.root })
              let assert Ok(new) =
                box.publish_revision(context, hub, box_id, b, stored.cid, 3)
              #(Some(new.seq), Some(stored.cid))
            }
          }
          let #(next, task) = case result {
            Finished(outcome) -> #(terminals.Concluded(outcome), None)
            Fetching(request:, env:, k:) -> #(
              terminals.Fetch(request),
              Some(#(
                // Only spawn a task after it's committed
                fn() {
                  let result =
                    httpc.send_bits(request)
                    |> result.map_error(string.inspect)
                  // TODO is a counter better than self
                  process.send(self, Fetched(task: process.self(), result:))
                },
                env,
                k,
              )),
            )
          }

          // TODO don't save box event if no fs root
          // modified
          let event =
            data.CheckpointCommitted(terminal_id:, root:, merged:, next:)
          let task =
            option.map(task, fn(task) {
              let #(func, env, k) = task
              #(process.spawn(func), env, k)
            })
          // TODO tackle doing the work async, we should save and build state the same way as restoring.
          case storage.append_event(context, event, Some(row.seq)) {
            Ok(row) -> Worker(..state, previous: row.seq, task:)
            Error(reason) -> {
              io.println_error(string.inspect(reason))
              Worker(..state, previous: row.seq)
            }
          }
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
        Some(#(task, env, k)) if pid == task -> {
          let base = case box.latest(context, box_id) {
            Ok(Some(data.Revision(seq:, ..))) -> seq
            // TODO not on the zero
            Ok(None) -> 0
            Error(_) -> panic
          }

          let event = data.Fetched(terminal_id:, base:, result:)
          let assert Ok(_row) =
            storage.append_event(context, event, Some(previous))
          // let cached = todo as "needed from inference"
          let cached = dict.new()
          // TODO real root

          let root = mfs.Directory([])
          let #(_result, _updated) =
            block.resume(fetch.encode(result), env, k)
            |> run_loop(root, context, cached)

          // TODO make use of the terminal.continue function once switched to always passing around revisions
          // Failure to write to the DB should be retried until it succeeds or the process dies
          // Aditionally a user might send halt.

          actor.continue(state)
        }
        _ -> actor.continue(state)
      }
    }
  }
}
