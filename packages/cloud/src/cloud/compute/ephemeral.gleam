//// Copy check from terminal
//// Copy policy from execute
//// Rename terminal to durable, mark it as a work in progress
////
//// What do we do to show the break 

import cloud/compute/box
import cloud/compute/platform
import cloud/compute/terminal
import cloud/storage
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/dict
import gleam/erlang/process
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/pair
import gleam/result
import morph/analysis
import morph/repl/history
import ogre/origin
import reki
import simplifile
import touch_grass/harness/computer
import touch_grass/source
import unixfs
import youid/uuid

/// This is the attach operation
/// Returns a pid
pub fn attach(
  registry: reki.Registry(String, terminal.Message),
  box_id: String,
  context: storage.Context,
  hub: origin.Origin,
) -> Result(process.Subject(terminal.Message), actor.StartError) {
  let terminal_id = uuid.v4_string()
  reki.lookup_or_start(registry, terminal_id, start(_, box_id, context, hub))
}

pub fn start(id, box_id, context, hub) {
  actor.new_with_initialiser(2000, fn(self) {
    let state =
      Worker(
        self:,
        id:,
        box_id:,
        task: None,
        context:,
        hub:,
        scope: [],
        history: [],
      )
    Ok(actor.initialised(state) |> actor.returning(self))
  })
  |> actor.on_message(handle)
  |> actor.start()
}

pub fn submit_code(registry, terminal_id, cursor, code) {
  use worker <- result.try(get_worker(registry, terminal_id))
  process.call(worker, 5000, terminal.SubmitCode(_, cursor, code))
}

fn get_worker(registry, terminal_id) {
  reki.lookup(registry, terminal_id)
  |> option.to_result(terminal.WorkerMissing)
}

pub type Worker {
  Worker(
    self: process.Subject(terminal.Message),
    id: String,
    box_id: String,
    task: Option(#(terminal.Task, Segment)),
    context: storage.Context,
    hub: origin.Origin,
    scope: List(#(String, state.Value(source.Location))),
    history: List(Entry),
  )
}

pub type Segment {
  Segment(
    source: ir.Node(source.Location),
    cached: dict.Dict(List(unixfs.Segment), cache.Module(source.Location)),
    effects: List(history.EffectRecord(source.Location)),
  )
}

pub type Entry {
  Entry(
    outcome: history.Outcome(source.Location),
    effects: List(history.EffectRecord(source.Location)),
    source: ir.Node(source.Location),
  )
}

// morph history should be reused

pub fn handle(state: Worker, message: terminal.Message) {
  case message {
    // Ignore cursor we just send in 0 and return error if busy
    terminal.SubmitCode(reply:, cursor: _, code:) -> {
      let return = {
        use Nil <- result.try(case option.is_some(state.task) {
          False -> Ok(Nil)
          True -> Error(terminal.Busy)
        })
        let Worker(context:, ..) = state
        use source <- result.try(terminal.parse_source(code))
        use #(_, _, root) <- result.try(
          box.head(context, state.box_id)
          |> result.map_error(terminal.BoxError),
        )
        let inference = analysis.repl_context(state.scope, source.1)
        use cached <- result.try(terminal.check_source(
          checkable_block(source),
          inference,
          root,
          context,
        ))
        let segment = Segment(source:, cached:, effects: [])
        let state = loop(block.execute(source, state.scope), state, segment)
        Ok(#(0, state))
      }
      let result = result.map(return, pair.first)
      let state = result.map(return, pair.second) |> result.unwrap(state)

      process.send(reply, result)
      actor.continue(state)
    }
    terminal.GetStatus(reply:) -> {
      let working = option.is_some(state.task)
      process.send(reply, terminal.Status(working:, head: 0))
      actor.continue(state)
    }
    terminal.Completed(task:, receipt:) -> {
      case state.task {
        Some(#(terminal.Task(pid:, env:, k:, cached: _), segment))
          if pid == task
        -> {
          let state = Worker(..state, task: None)
          let state =
            terminal.receipt_to_value(receipt)
            |> block.resume(env, k)
            |> loop(state, segment)
          actor.continue(state)
        }
        _ -> actor.continue(state)
      }
    }
    terminal.Halt(reply:) -> {
      let state = Worker(..state, task: None)
      // Zero as no particular traking in ephemeral
      process.send(reply, terminal.Status(working: False, head: 0))
      actor.continue(state)
    }
  }
}

// parse_block represents an omitted result as a vacant node with an empty
// span. Check it as unit, but execute the original block so it returns None.
// TODO remove this analysing a block would be a better API. Look for other places with it.
fn checkable_block(node) {
  case node {
    #(ir.Let(label, value, rest), meta) -> #(
      ir.Let(label, value, checkable_block(rest)),
      meta,
    )
    #(ir.Vacant, source.Location(_, source.Text(_, #(0, 0))) as meta) -> #(
      ir.Empty,
      meta,
    )
    _ -> node
  }
}

fn loop(return, state: Worker, segment: Segment) -> Worker {
  case return {
    Ok(#(value, scope)) -> {
      let state = Worker(..state, scope:)
      history.Success(value)
      |> finish(state, segment)
    }
    Error(#(reason, meta, env, k) as debug) -> {
      let source.Location(origin, _) = meta
      case reason {
        break.UnhandledEffect(label, input) -> {
          let effect = computer.cast(label, input)
          case effect {
            Ok(effect) -> {
              case platform.perform(effect, origin) {
                platform.Resume(value:) ->
                  value
                  |> block.resume(env, k)
                  |> loop(state, segment)
                platform.Mutate(action) -> {
                  let Worker(context:, hub:, box_id:, ..) = state
                  case box.edit_file_latest(context, hub, box_id, action) {
                    Ok(_revision) -> v.ok(v.unit())
                    Error(reason) -> v.error(v.String(box.describe(reason)))
                  }
                  |> block.resume(env, k)
                  |> loop(state, segment)
                }
                platform.FileSystem(query) -> {
                  let Worker(context:, box_id:, ..) = state

                  case box.head(context, box_id) {
                    Ok(#(_, _, root)) -> {
                      case storage.run(context, query(root)) {
                        Ok(Ok(value)) -> v.ok(value)
                        Ok(Error(reason)) ->
                          v.error(v.String(simplifile.describe_error(reason)))
                        Error(_) ->
                          v.error(v.String("failed to access file system"))
                      }
                    }
                    Error(reason) -> v.error(v.String(box.describe(reason)))
                  }
                  |> block.resume(env, k)
                  |> loop(state, segment)
                }
                platform.Wait(action) -> {
                  let pid =
                    process.spawn(fn() {
                      terminal.run_action(action, state.self)
                    })
                  let task =
                    terminal.Task(pid:, env:, k:, cached: segment.cached)
                  Worker(..state, task: Some(#(task, segment)))
                }
                platform.Unimplemented ->
                  history.Exception(debug) |> finish(state, segment)
              }
            }
            Error(break) ->
              history.Exception(#(break, meta, env, k))
              |> finish(state, segment)
          }
        }
        break.UndefinedReference(ir.Relative(location:)) ->
          case terminal.relative_value(origin, location, segment.cached) {
            Ok(value) ->
              block.resume(value, env, k)
              |> loop(state, segment)
            Error(Nil) -> history.Exception(debug) |> finish(state, segment)
          }
        _ -> history.Exception(debug) |> finish(state, segment)
      }
    }
  }
}

fn finish(outcome, state: Worker, segment: Segment) {
  let Segment(source:, cached: _, effects:) = segment

  let entry = Entry(outcome:, effects:, source:)
  let history = [entry, ..state.history]
  Worker(..state, history:)
}
