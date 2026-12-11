//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

// filesystem in touch grass should be somewhere else, maybe unixfs
import cloud/compute/box
import cloud/compute/execute
import cloud/file_system
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/analysis/type_/binding/error as type_error
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/expression
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import eyg/parser
import eyg/parser/parser as syntax
import filepath
import gleam/bit_array
import gleam/crypto
import gleam/dict
import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/httpc
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/pair
import gleam/result
import gleam/string
import overlay/agent
import pog
import reki
import touch_grass/cryptography/hash
import touch_grass/decode_json
import touch_grass/fetch
import touch_grass/file_system.{resolve_path} as _
import touch_grass/flip
import touch_grass/harness/computer
import touch_grass/interface
import touch_grass/now
import touch_grass/random
import touch_grass/source
import unixfs/mfs

pub type Error {
  // Syntax error or using unpinned references
  CodeError(String)
  BoxError(box.BoxError)
  ConcurrencyCheckFailed(head: Int, cursor: Int)
  DatabaseError(pog.QueryError)
  // Code sent earlier has not finished, such as when the service stopped while it ran.
  StillWorking
  TerminalNotFound
  WorkerNotStarted(actor.StartError)
}

/// Code that is checked, ready to run.
pub type Node =
  ir.Node(source.Location)

/// The variables earlier code leaves for the code sent after it, with their types.
pub type Scope {
  Scope(values: state.Scope(source.Location), types: infer.Context)
}

/// The scope of a terminal before any code is sent to it.
pub fn empty_scope() -> Scope {
  // TODO move interface.types to a general policy approach
  let types =
    infer.pure() |> infer.with_effects(interface.types(computer.effects()))
  Scope(values: [], types:)
}

/// Code cannot refer to packages or files yet.
/// check within a root
/// check.check_module from the mfs package assumes all the files are loaded into memory already
/// Code is checked with the types of the variables `types` has,
/// the types of the variables it leaves are returned with it.
pub fn check(
  code: String,
  types: infer.Context,
  root,
  context,
) -> Result(_, String) {
  use source <- result.try(parse(code))
  let #(analysis, cached) = type_check(source, types, root, context)
  // Code that ends with assignments has nothing after them.
  let errors =
    infer.all_errors(analysis)
    |> list.filter(fn(error) { error.1 != type_error.Todo })
  case errors {
    [] -> Ok(#(source, cached, leaves(types, analysis)))
    [_, ..] -> Error("type errors")
  }
}

// Code is text or a program as DAG-JSON, such as one built in the structural editor.
// Code can end with assignments, for the code sent after it to use.
fn parse(code) {
  case parser.block_from_string(code) {
    Ok(#(#(assignments, tail), [])) -> {
      let tail = option.unwrap(tail, #(ir.Vacant, #(0, 0)))
      list.fold(assignments, tail, fn(then, assignment) {
        let #(label, value, span) = assignment
        #(ir.Let(label, value, then), span)
      })
      |> ir.map_annotation(fn(span) {
        source.Location(source.Inline, source.Text(code, span))
      })
      |> Ok
    }
    Ok(#(_, [#(token, at), ..])) ->
      Error(parser.format_error(syntax.TrailingTokens(token, at), code))
    Error(_) -> source.parse(code, source.Inline)
  }
}

// The types of the variables code leaves are those in scope after its last assignment.
fn leaves(types: infer.Context, analysis: infer.Analysis(_)) {
  infer.Context(
    ..types,
    env: tail_scope(analysis.tree),
    bindings: analysis.bindings,
  )
}

fn tail_scope(tree) {
  case tree {
    #(ir.Let(_, _, then), _) -> tail_scope(then)
    #(_, #(_, _, _, scope)) -> scope
  }
}

fn type_check(source, types, root, context) {
  infer.check(types, source)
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
    case
      storage.run(
        context,
        mfs.read(
          root,
          // TODO remove this list.filter and split to somewhere better
          string.split(path, "/") |> list.filter(fn(part) { part != "" }),
        ),
      )
    {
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

/// Code runs until it finishes or makes a request.
pub type Run {
  /// What the code returned, with the variables it leaves, or why it failed.
  Finished(Result(#(String, Scope), String))
  /// The code is waiting for the response to a request, `resume` continues it with the response.
  Fetching(
    request: Request(BitArray),
    resume: fn(Result(Response(BitArray), String)) -> Run,
  )
}

/// Results and errors are returned as strings
/// TODO better errors
/// Code runs with the variables of `scope`, `types` are the types of the variables it leaves, see `check`.
pub fn run(source: Node, cached, scope: Scope, types) -> Run {
  run_loop(block.execute(source, scope.values), cached, types)
}

fn run_loop(return, cached, types) -> Run {
  case return {
    Ok(#(value, values)) ->
      Finished(
        Ok(#(
          value |> option.map(agent.inspect_result) |> option.unwrap(""),
          Scope(values:, types:),
        )),
      )
    Error(#(reason, meta, env, k) as debug) ->
      case reason {
        break.UnhandledEffect(label, input) -> {
          // In Loam there is a separate platform/computer module that implements computer.execute
          // That separation doesn't exist here so we can track output and state etc.
          let effect = computer.cast(label, input)
          case effect {
            Ok(effect) -> {
              case perform(effect) {
                Resume(value:) ->
                  run_loop(block.resume(value, env, k), cached, types)
                Fetch(request) ->
                  Fetching(request, fn(response) {
                    block.resume(fetch.encode(response), env, k)
                    |> run_loop(cached, types)
                  })
                Unimplemented -> Finished(Error(execute.describe_debug(debug)))
              }
            }
            Error(break) ->
              Finished(Error(execute.describe_debug(#(break, meta, env, k))))
          }
        }
        break.UndefinedReference(ir.Relative(location:)) -> {
          let source.Location(origin, _) = meta
          // NOTE this "/" works because the terminal is always running at the top level
          let dir = source.base(origin, "/")
          let assert Ok(path) = resolve_path(dir, location)
          let assert Ok(cache.Module(value:, ..)) = dict.get(cached, path)
          run_loop(block.resume(value, env, k), cached, types)
        }
        _ -> Finished(Error(execute.describe_debug(debug)))
      }
  }
}

pub type Effect {
  Resume(value: state.Value(source.Location))
  // The request is sent once it is committed.
  Fetch(Request(BitArray))
  Unimplemented
}

fn perform(effect: computer.Effect) {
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
    computer.Fetch(request) -> Fetch(request)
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
    computer.WriteFile(_) -> Unimplemented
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
  Subscribe(
    reply: process.Subject(Result(Nil, Error)),
    subscriber: process.Subject(#(Int, terminals.Event)),
    after: Int,
  )
  SubscriberDown(process.Down)
  Halt(reply: process.Subject(Result(Nil, Error)))
  Clear(reply: process.Subject(Result(Int, Error)), cursor: Int)
  // A task ran code until it finished or made a request.
  Ran(task: process.Pid, base: box.Snapshot, run: Run)
  // A task received the response to a request, or why there is none.
  Responded(
    task: process.Pid,
    response: Result(Response(BitArray), String),
    resume: fn(Result(Response(BitArray), String)) -> Run,
  )
}

pub type Status {
  Status(working: Bool, head: Int)
}

pub fn start_worker(init_args, context) {
  actor.new_with_initialiser(2000, init(_, context, init_args))
  |> actor.on_message(handle)
  |> actor.start()
}

pub fn submit_code(registry, context, terminal_id, cursor, code) {
  use worker <- result.try(get_worker(registry, context, terminal_id))
  process.call(worker, 5000, SubmitCode(_, cursor, code))
}

/// Send each event of the terminal after `after`, with its sequence, to the subscriber,
/// then each event as it is recorded, until the subscriber's process stops.
pub fn subscribe(registry, context, terminal_id, after, subscriber) {
  use worker <- result.try(get_worker(registry, context, terminal_id))
  process.call(worker, 5000, Subscribe(_, subscriber, after))
}

/// Stop the code running in the terminal, such as code waiting for a response.
/// A terminal that is not running has nothing to halt.
pub fn halt(registry, context, terminal_id) {
  use worker <- result.try(get_worker(registry, context, terminal_id))
  process.call(worker, 5000, Halt)
}

/// Clear the variables of earlier code, code sent after this starts without them.
/// Like submitting code it is sent after the cursor, the cursor after it is returned.
pub fn clear(registry, context, terminal_id, cursor) {
  use worker <- result.try(get_worker(registry, context, terminal_id))
  process.call(worker, 5000, Clear(_, cursor))
}

// Reki links to children and will shut them down if reki shuts them down
fn get_worker(registry, context, terminal_id) {
  reki.lookup_or_start(registry, terminal_id, fn(terminal_id) {
    start_worker(InitArgs(terminal_id:), context)
  })
  |> result.map_error(fn(reason) {
    case reason {
      actor.InitFailed(reason) if reason == not_found -> TerminalNotFound
      _ -> WorkerNotStarted(reason)
    }
  })
}

// Why a worker is not started for a terminal without events.
const not_found = "terminal not found"

// Internal worker process

pub type Worker {
  Worker(
    id: String,
    box_id: String,
    previous: Int,
    working: Bool,
    context: storage.Context,
    subscribers: List(process.Subject(#(Int, terminals.Event))),
    self: process.Subject(Message),
    // Code runs, and requests are sent, in a task linked to the worker so the code can be halted.
    task: Option(process.Pid),
    // The variables of earlier code, they are found when code is first sent to the worker.
    scope: Option(Scope),
  )
}

fn init(self, context, init_args) {
  let InitArgs(terminal_id:) = init_args
  case storage.terminal_history(context, terminal_id) {
    Ok(history) ->
      case replay(history) {
        Ok(#(box_id, #(previous, working))) -> {
          let state =
            Worker(
              id: terminal_id,
              box_id:,
              previous:,
              working:,
              context:,
              subscribers: [],
              self:,
              task: None,
              scope: None,
            )
          let selector =
            process.new_selector()
            |> process.select(self)
            |> process.select_monitors(SubscriberDown)
          actor.initialised(state)
          |> actor.selecting(selector)
          |> actor.returning(self)
          |> Ok
        }
        Error(Nil) -> Error(not_found)
      }
    Error(_) -> Error("unable to fetch history")
  }
}

// The first event of a terminal is always attached, a terminal without events does not exist.
fn replay(history) {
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
        terminals.Attached(..) | terminals.Halted | terminals.Cleared -> False
        terminals.CodeSubmitted(..) | terminals.Resumed(..) -> True
        terminals.CheckpointCommitted(next:, ..) ->
          case next {
            terminals.Fetch(_) -> True
            terminals.Concluded(_) -> False
          }
      }
      do_replay(rest, seq, working)
    }
    [] -> #(seq, working)
  }
}

fn handle(state: Worker, message: Message) -> actor.Next(Worker, a) {
  let Worker(id: terminal_id, box_id:, previous:, working:, context:, ..) =
    state
  case message {
    SubmitCode(reply:, cursor:, code:) -> {
      let result = {
        use Nil <- result.try(case cursor == previous {
          True -> Ok(Nil)
          False -> Error(ConcurrencyCheckFailed(head: previous, cursor:))
        })

        use Nil <- result.try(case working {
          True -> Error(StillWorking)
          False -> Ok(Nil)
        })
        use scope <- result.try(case state.scope {
          Some(scope) -> Ok(scope)
          None -> earlier_scope(context, terminal_id, box_id)
        })
        let state = Worker(..state, scope: Some(scope))
        // The box can move in the background
        use base <- result.try(head(context, box_id))
        // Result is ignored handled by the process.send(reply)
        // First event is always attached
        use #(source, cached, types) <- result.try(
          check(code, scope.types, base.root, context)
          |> result.map_error(CodeError),
        )

        let submitted = terminals.CodeSubmitted(base: base.seq, code:)
        // storage accepts an org bound context, maybe it should be moved to org/tenant as a name not storage
        use state <- result.try(case record(state, submitted) {
          Ok(state) -> Ok(state)
          // Another event followed the cursor first.
          Error(pog.ConstraintViolated(
            constraint: "entity_version_conflict",
            ..,
          )) -> Error(ConcurrencyCheckFailed(head: previous, cursor:))
          Error(reason) -> Error(DatabaseError(reason))
        })
        Ok(#(base, state, fn() { run(source, cached, scope, types) }))
      }
      // Can end in a bad

      let state = case result {
        Ok(#(base, state, run)) -> {
          process.send(reply, Ok(state.previous))
          // Outcome is saved as a string because we don't need that value going forward
          // TODO source should be commited as AST because that is stable
          // update filesystem/then is the process of using a transaction
          start_task(state, fn(task) { Ran(task, base, run()) })
        }
        Error(reason) -> {
          process.send(reply, Error(reason))
          state
        }
      }
      actor.continue(state)
    }
    GetStatus(reply:) -> {
      process.send(reply, Status(working:, head: state.previous))
      actor.continue(state)
    }
    // The worker is the only writer of the terminal's events, so none are missed between the history and those that follow.
    Subscribe(reply:, subscriber:, after:) ->
      case storage.terminal_history(context, terminal_id) {
        Ok(history) -> {
          list.each(history, fn(entry) {
            case entry.0 > after {
              True -> process.send(subscriber, entry)
              False -> Nil
            }
          })
          let _ = case process.subject_owner(subscriber) {
            Ok(pid) -> Ok(process.monitor(pid))
            Error(Nil) -> Error(Nil)
          }
          process.send(reply, Ok(Nil))
          let subscribers = [subscriber, ..state.subscribers]
          actor.continue(Worker(..state, subscribers:))
        }
        Error(reason) -> {
          process.send(reply, Error(DatabaseError(reason)))
          actor.continue(state)
        }
      }
    SubscriberDown(process.ProcessDown(pid:, ..)) -> {
      let subscribers =
        list.filter(state.subscribers, fn(subscriber) {
          process.subject_owner(subscriber) != Ok(pid)
        })
      actor.continue(Worker(..state, subscribers:))
    }
    SubscriberDown(process.PortDown(..)) -> actor.continue(state)
    Ran(task:, base:, run:) if Some(task) == state.task ->
      actor.continue(continue(state, base, run))
    Responded(task:, response:, resume:) if Some(task) == state.task -> {
      let resumed = {
        use base <- result.try(head(state.context, state.box_id))
        let resumed = terminals.Resumed(base: base.seq, response:)
        use state <- result.map(
          record(state, resumed) |> result.map_error(DatabaseError),
        )
        start_task(state, fn(task) { Ran(task, base, resume(response)) })
      }
      actor.continue(stuck(state, resumed))
    }
    // A task that was halted.
    Ran(..) | Responded(..) -> actor.continue(state)
    Clear(reply:, cursor:) -> {
      let cleared = case cursor == previous, working {
        False, _ -> Error(ConcurrencyCheckFailed(head: previous, cursor:))
        True, True -> Error(StillWorking)
        True, False ->
          record(state, terminals.Cleared) |> result.map_error(DatabaseError)
      }
      case cleared {
        Ok(state) -> {
          process.send(reply, Ok(state.previous))
          actor.continue(Worker(..state, scope: Some(empty_scope())))
        }
        Error(reason) -> {
          process.send(reply, Error(reason))
          actor.continue(state)
        }
      }
    }
    Halt(reply:) -> {
      case state.task {
        Some(task) -> {
          process.unlink(task)
          process.kill(task)
        }
        None -> Nil
      }
      let state = Worker(..state, task: None)
      case state.working {
        False -> {
          process.send(reply, Ok(Nil))
          actor.continue(state)
        }
        True ->
          case record(state, terminals.Halted) {
            Ok(state) -> {
              process.send(reply, Ok(Nil))
              actor.continue(Worker(..state, working: False))
            }
            Error(reason) -> {
              process.send(reply, Error(DatabaseError(reason)))
              actor.continue(state)
            }
          }
      }
    }
  }
}

// The variables left by the code sent to the terminal, found by running the code again.
// Code that failed or was halted leaves the variables as they were, clearing removes them all.
// Requests are answered with the responses recorded rather than sent again.
fn earlier_scope(context, terminal_id, box_id) {
  use history <- result.try(
    storage.terminal_history(context, terminal_id)
    |> result.map_error(DatabaseError),
  )
  list.try_fold(history, #(empty_scope(), []), fn(replay, entry) {
    let #(scope, running) = replay
    case entry.1 {
      terminals.CodeSubmitted(..) -> Ok(#(scope, [entry.1]))
      terminals.Resumed(..) -> Ok(#(scope, [entry.1, ..running]))
      terminals.CheckpointCommitted(next: terminals.Concluded(Ok(_)), ..) -> {
        use scope <- result.map(rerun(
          context,
          box_id,
          scope,
          list.reverse(running),
        ))
        #(scope, [])
      }
      terminals.CheckpointCommitted(next: terminals.Concluded(Error(_)), ..)
      | terminals.Halted -> Ok(#(scope, []))
      terminals.Cleared -> Ok(#(empty_scope(), []))
      _ -> Ok(replay)
    }
  })
  |> result.map(pair.first)
}

fn rerun(context, box_id, scope: Scope, events) {
  case events {
    [terminals.CodeSubmitted(base:, code:), ..responses] -> {
      use root <- result.try(root_at(context, box_id, base))
      use #(source, cached, types) <- result.try(
        check(code, scope.types, root, context) |> result.map_error(CodeError),
      )
      answer(run(source, cached, scope, types), responses)
    }
    _ -> Error(CodeError("earlier code cannot be run again"))
  }
}

fn answer(run, responses) {
  case run, responses {
    Finished(Ok(#(_, scope))), [] -> Ok(scope)
    Fetching(resume:, ..), [terminals.Resumed(response:, ..), ..responses] ->
      answer(resume(response), responses)
    _, _ -> Error(CodeError("earlier code ran differently"))
  }
}

// The files of the box at a revision, a box without revisions has an empty directory.
fn root_at(context, box_id, base) {
  case base {
    0 -> Ok(file_system.empty_dir())
    _ ->
      case storage.get_box_revision(context, box_id, base) {
        Ok(Some(revision)) ->
          box.stored_root(revision.root) |> result.map_error(BoxError)
        Ok(None) -> Error(BoxError(box.Missing))
        Error(reason) -> Error(DatabaseError(reason))
      }
  }
}

// Code runs against the latest files of the box, a box without files has an empty directory.
fn head(context, box_id) {
  use snapshot <- result.map(
    box.latest(context, box_id) |> result.map_error(BoxError),
  )
  option.unwrap(snapshot, box.Snapshot(seq: 0, root: file_system.empty_dir()))
}

// What the code does next is committed, a request is sent once it is committed
// and the code continues with its response against the latest files of the box.
fn continue(state: Worker, base: box.Snapshot, run) -> Worker {
  let next = case run {
    Finished(outcome) -> terminals.Concluded(result.map(outcome, pair.first))
    Fetching(request:, ..) -> terminals.Fetch(request)
  }
  // TODO don't save box event if no fs root
  let committed =
    terminals.CheckpointCommitted(root: base.root, merged: base.seq, next:)
  let continued = {
    use state <- result.map(
      record(state, committed) |> result.map_error(DatabaseError),
    )
    case run {
      Finished(Ok(#(_, scope))) ->
        Worker(..state, working: False, task: None, scope: Some(scope))
      Finished(Error(_)) -> Worker(..state, working: False, task: None)
      Fetching(request:, resume:) ->
        start_task(state, fn(task) {
          let response =
            httpc.send_bits(request) |> result.map_error(string.inspect)
          Responded(task, response, resume)
        })
    }
  }
  stuck(state, continued)
}

// Code that cannot continue has not finished, nothing more can be sent to the terminal until it is halted.
fn stuck(state, continued) {
  case continued {
    Ok(state) -> state
    Error(reason) -> {
      io.println_error(string.inspect(reason))
      Worker(..state, working: True, task: None)
    }
  }
}

// The task sends what it does to the worker, and does nothing more once it is halted.
fn start_task(state: Worker, task: fn(process.Pid) -> Message) -> Worker {
  let self = state.self
  let pid = process.spawn(fn() { process.send(self, task(process.self())) })
  Worker(..state, working: True, task: Some(pid))
}

// Record the event after the terminal's last and send it to the subscribers.
fn record(state: Worker, event) {
  let stored = write(state.id, event)
  use row <- result.map(storage.append_event(
    state.context,
    stored,
    Some(state.previous),
  ))
  list.each(state.subscribers, process.send(_, #(row.seq, event)))
  Worker(..state, previous: row.seq)
}

// The event as it is stored with the events of the organisation.
fn write(terminal_id, event) {
  case event {
    terminals.Attached(box_id:) -> data.TerminalAttached(terminal_id:, box_id:)
    terminals.CodeSubmitted(base:, code:) ->
      data.CodeSubmitted(terminal_id:, base:, code:)
    terminals.CheckpointCommitted(root:, merged:, next:) ->
      data.CheckpointCommitted(terminal_id:, root:, merged:, next:)
    terminals.Resumed(base:, response:) ->
      data.TerminalResumed(terminal_id:, base:, response:)
    terminals.Halted -> data.TerminalHalted(terminal_id:)
    terminals.Cleared -> data.TerminalCleared(terminal_id:)
  }
}
