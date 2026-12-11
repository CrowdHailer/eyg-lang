//// Run the a sequence of code in a terminal.
//// 
//// Terminals are attached to boxes.
//// Imports and file operations are resolved in the box.

import cloud/compute/box
import cloud/compute/execute
import cloud/file_system
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/erlang/process
import gleam/io
import gleam/option.{Some}
import gleam/otp/actor
import gleam/result
import gleam/string
import overlay/agent
import pog
import reki
import touch_grass/harness/computer
import touch_grass/source

pub type Error {
  // Syntax error or using unpinned references
  CodeError(String)
  BoxError(box.BoxError)
  ConcurrencyCheckFailed(head: Int, cursor: Int)
  DatabaseError(pog.QueryError)
}

/// Code that is checked, ready to run.
pub type Node =
  ir.Node(source.Location)

/// Code cannot refer to packages or files yet.
/// check within a root
/// check.check_module from the mfs package assumes all the files are loaded into memory already
pub fn check(code: String) -> Result(Node, String) {
  use source <- result.try(source.parse(code, source.Inline))
  case ir.list_references(source) {
    [] -> Ok(source)
    [_, ..] -> Error("code cannot refer to packages or files")
  }
}

// TODO use
pub fn type_check(source) {
  infer.pure()
  |> infer.check(source)
  |> check_loop(Nil, Nil)
}

fn check_loop(step, cached, root) {
  case step {
    infer.Done(analysis) -> #(analysis, cached, root)
    infer.Lookup(reference, resume) -> {
      let type_ = lookup_type(reference, cached, root)
      check_loop(resume(result.replace_error(type_, Nil)), cached, root)
    }
  }
}

// TODO implement caching
// TODO share this code with execute
fn lookup_type(reference, _cached, _root) {
  case reference {
    ir.Relative(location: _) -> {
      // resolve relative
      Error(Nil)
    }
    _ -> Error(Nil)
  }
}

/// Results and errors are returned as strings
/// TODO better errors
pub fn run(source: Node) -> Result(String, String) {
  case run_loop(block.execute(source, [])) {
    Ok(#(value, _scope)) ->
      Ok(value |> option.map(agent.inspect_result) |> option.unwrap(""))
    Error(debug) -> Error(execute.describe_debug(debug))
  }
}

fn run_loop(return) {
  case return {
    Ok(value) -> Ok(value)
    Error(#(reason, meta, env, k) as debug) ->
      case reason {
        break.UnhandledEffect(label, input) -> {
          // In Loam there is a separate platform/computer module that implements computer.execute
          // That separation doesn't exist here so we can track output and state etc.
          let effect = computer.cast(label, input)
          case effect {
            Ok(effect) -> {
              case perform(effect) {
                Resume(value:) -> run_loop(block.resume(value, env, k))
                Unimplemented -> Error(debug)
              }
            }
            Error(break) -> Error(#(break, meta, env, k))
          }
        }
        _ -> Error(debug)
      }
  }
}

pub type Effect {
  Resume(value: state.Value(source.Location))
  Unimplemented
}

fn perform(effect: computer.Effect) {
  case effect {
    computer.AppendFile(_) -> Unimplemented
    computer.CreateKey(_) -> Unimplemented
    computer.Cwd -> cwd()
    computer.DecodeJson(_) -> Unimplemented
    computer.DeleteFile(path: _) -> Unimplemented
    computer.Env(name: _) -> Unimplemented
    computer.Exit(status: _) -> Unimplemented
    computer.EygParse(source: _) -> Unimplemented
    computer.Fetch(_) -> Unimplemented
    computer.Flip -> Unimplemented
    computer.Hash(_) -> Unimplemented
    computer.MakeDirectory(path: _) -> Unimplemented
    computer.Now -> Unimplemented
    computer.Random(_) -> Unimplemented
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

// fn decode_json(bytes) {
//   Ok(decode_json.sync(bytes))
// }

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
  let assert Ok(worker) = get_worker(registry, context, terminal_id)
  process.call(worker, 5000, SubmitCode(_, cursor, code))
}

// Reki links to children and will shut them down if reki shuts them down
fn get_worker(registry, context, terminal_id) {
  reki.lookup_or_start(registry, terminal_id, fn(terminal_id) {
    start_worker(InitArgs(terminal_id:), context)
  })
}

// Internal worker process

pub type Worker {
  Worker(
    id: String,
    box_id: String,
    previous: Int,
    working: Bool,
    context: storage.Context,
  )
}

// Worker doesn't need reference to self
fn init(self, context, init_args) {
  let InitArgs(terminal_id:) = init_args
  case storage.terminal_history(context, terminal_id) {
    Ok(history) -> {
      let #(box_id, #(previous, working)) = replay(history)
      let state =
        Worker(id: terminal_id, box_id:, previous:, working:, context:)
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
      }
      do_replay(rest, seq, working)
    }
    [] -> #(seq, working)
  }
}

fn handle(state: Worker, message: Message) -> actor.Next(Worker, a) {
  let Worker(id: terminal_id, box_id:, previous:, working:, context:) = state
  case message {
    SubmitCode(reply:, cursor:, code:) -> {
      let result = {
        use Nil <- result.try(case cursor == previous {
          True -> Ok(Nil)
          False -> Error(ConcurrencyCheckFailed(head: previous, cursor:))
        })

        case working {
          False -> Nil
          True -> panic as "still working"
        }
        // Result is ignored handled by the process.send(reply)
        // First event is always attached
        use source <- result.try(check(code) |> result.map_error(CodeError))

        // The box can move in the background
        use snapshot <- result.try(
          box.latest(context, box_id) |> result.map_error(BoxError),
        )

        let base =
          option.unwrap(
            snapshot,
            box.Snapshot(seq: 0, root: file_system.empty_dir()),
          )
        let event = data.CodeSubmitted(terminal_id:, base: base.seq, code:)
        // storage accepts an org bound context, maybe it should be moved to org/tenant as a name not storage
        use row <- result.try(
          storage.append_event(context, event, Some(previous))
          |> result.map_error(DatabaseError),
        )
        Ok(#(source, base, row))
      }
      // Can end in a bad

      let state = case result {
        Ok(#(source, base, row)) -> {
          process.send(reply, Ok(row.seq))
          let outcome = run(source)
          // Outcome is saved as a string because we don't need that value going forward
          // TODO source should be commited as AST because that is stable
          // echo outcome
          // TODO run the code
          // save with the latest box
          // update filesystem/then is the process of using a transaction
          // TODO equivalent of publish
          let next = case outcome {
            Ok(value) -> terminals.Concluded(Ok(value))
            Error(reason) -> terminals.Concluded(Error(reason))
          }
          let merged = base.seq
          let unchanged = base.root

          // TODO don't save box event if no fs root
          let event =
            data.CheckpointCommitted(
              terminal_id:,
              root: unchanged,
              merged:,
              next:,
            )
          case storage.append_event(context, event, Some(row.seq)) {
            Ok(row) -> Worker(..state, previous: row.seq)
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
      process.send(reply, Status(working:, head: state.previous))
      actor.continue(state)
    }
  }
}
