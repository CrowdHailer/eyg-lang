//// Copy check from terminal
//// Rename terminal to durable, mark it as a work in progress
////
//// What do we do to show the break 

import cloud/beam/box_session

import cloud/compute/box
import cloud/compute/execute
import cloud/compute/platform
import cloud/compute/resources
import cloud/compute/terminal
import cloud/storage
import cloud/storage/data/terminals
import cloud/wasm
import eyg/analysis/inference/levels_j/contextual as infer
import eyg/hub/cache
import eyg/interpreter/block
import eyg/interpreter/break
import eyg/interpreter/state
import eyg/interpreter/value as v
import eyg/ir/tree as ir
import gleam/dict
import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/pair
import gleam/result
import morph/analysis
import morph/repl/history
import ogre/origin
import overlay/agent
import reki
import simplifile
import touch_grass/interface
import touch_grass/policy
import touch_grass/source
import touch_grass/wasi_exec
import unixfs
import unixfs/mfs
import youid/uuid

/// Workers are registered under the organisation and box they can access.
pub type Registry =
  reki.Registry(#(String, String, String), Message)

pub type Turn {
  Turn(code: String, outcome: Option(Result(String, String)))
}

pub type Message {
  SubmitCode(
    reply: process.Subject(Result(Int, terminal.Error)),
    // This can be removed but it might have value, once we normalise ephemeral and durable terminals
    cursor: Int,
    code: String,
  )
  GetStatus(reply: process.Subject(terminal.Status))
  GetTurns(reply: process.Subject(List(Turn)), offset: Int)
  Completed(task: process.Pid, receipt: terminals.Receipt)
  Halt(reply: process.Subject(terminal.Status))
  /// Wait for the current turn, or get the last finished turn if idle.
  /// Returns None if no submission has been accepted.
  Wait(reply: process.Subject(Option(Turn)))
  IdleTimeout(finished: Int)
  Stop
}

pub fn attach(
  registry: Registry,
  box_id: String,
  context: storage.Context,
  hub: origin.Origin,
  policy: execute.Policy,
) -> Result(String, terminal.Error) {
  use _ <- result.try(
    box.latest(context, box_id) |> result.map_error(terminal.BoxError),
  )
  let terminal_id = uuid.v4_string()
  reki.lookup_or_start(
    registry,
    #(context.organisation, box_id, terminal_id),
    fn(_) { start(terminal_id, box_id, context, hub, policy) },
  )
  |> result.map_error(terminal.WorkerNotStarted)
  |> result.replace(terminal_id)
}

pub fn start(
  id: String,
  box_id: String,
  context: storage.Context,
  hub: origin.Origin,
  policy: execute.Policy,
) -> Result(actor.Started(process.Subject(Message)), actor.StartError) {
  actor.new_with_initialiser(2000, fn(self) {
    let state =
      Worker(
        self:,
        id:,
        task: None,
        context: Context(
          storage: context,
          hub:,
          box_id:,
          policy:,
          runtime: resources.new(context, hub, box_id),
        ),
        scope: [],
        history: [],
        finished: 0,
        waiting: [],
        idle_timer: schedule_idle_timeout(self, 0),
      )
    Ok(actor.initialised(state) |> actor.returning(self))
  })
  |> actor.on_message(handle)
  |> actor.start()
}

pub fn list(registry: Registry, organisation, box_id) {
  list.filter_map(reki.to_list(registry), fn(entry) {
    let #(#(org, box, id), _) = entry
    case org == organisation && box == box_id {
      True -> Ok(id)
      False -> Error(Nil)
    }
  })
}

pub fn submit_code(registry, organisation, terminal_id, cursor, code) {
  use result <- result.try(
    call(registry, organisation, terminal_id, SubmitCode(_, cursor, code)),
  )
  result
}

pub fn status(registry, organisation, terminal_id) {
  call(registry, organisation, terminal_id, GetStatus)
}

pub fn turns(registry, organisation, terminal_id, offset) {
  call(registry, organisation, terminal_id, GetTurns(_, offset))
}

pub fn halt(registry, organisation, terminal_id) {
  call(registry, organisation, terminal_id, Halt)
}

/// The last turn once it has finished, waiting up to `timeout` milliseconds.
pub fn wait(registry, organisation, terminal_id, timeout) {
  call_within(registry, organisation, terminal_id, Wait, timeout)
}

fn call(registry, organisation, terminal_id, message) {
  call_within(registry, organisation, terminal_id, message, 5000)
}

fn call_within(
  registry: Registry,
  organisation: String,
  terminal_id: String,
  message: fn(process.Subject(a)) -> Message,
  timeout: Int,
) -> Result(a, terminal.Error) {
  use worker <- result.try(
    list.find_map(reki.to_list(registry), fn(entry) {
      let #(#(org, _, id), worker) = entry
      case org == organisation && id == terminal_id {
        True -> Ok(worker)
        False -> Error(Nil)
      }
    })
    |> result.replace_error(terminal.WorkerMissing),
  )
  let reply = process.new_subject()
  process.send(worker, message(reply))
  process.receive(reply, timeout)
  |> result.replace_error(terminal.WorkerTimeout)
}

pub type Context {
  Context(
    storage: storage.Context,
    hub: origin.Origin,
    box_id: String,
    policy: execute.Policy,
    runtime: resources.Scope,
  )
}

pub type Worker {
  Worker(
    self: process.Subject(Message),
    id: String,
    task: Option(#(terminal.Task, Segment)),
    context: Context,
    scope: List(#(String, state.Value(source.Location))),
    history: List(Entry),
    finished: Int,
    waiting: List(process.Subject(Option(Turn))),
    idle_timer: process.Timer,
  )
}

pub type Segment {
  Segment(
    code: String,
    source: ir.Node(source.Location),
    cached: dict.Dict(List(unixfs.Segment), cache.Module(source.Location)),
    effects: List(history.EffectRecord(source.Location)),
  )
}

pub type Entry {
  Entry(
    code: String,
    outcome: history.Outcome(source.Location),
    effects: List(history.EffectRecord(source.Location)),
    source: ir.Node(source.Location),
  )
}

// morph history should be reused

pub fn handle(state: Worker, message: Message) {
  case message {
    // Ignore cursor we just send in 0 and return error if busy
    SubmitCode(reply:, cursor: _, code:) -> {
      let return = {
        use Nil <- result.try(case option.is_some(state.task) {
          False -> Ok(Nil)
          True -> Error(terminal.Busy)
        })
        use segment <- result.try(check(state.context, state.scope, code))
        let state =
          loop(
            block.execute(segment.source, state.scope),
            state.context,
            segment,
          )
          |> advance(state, segment)
        Ok(#(0, state))
      }
      let result = result.map(return, pair.first)
      let state = result.map(return, pair.second) |> result.unwrap(state)

      process.send(reply, result)
      actor.continue(state)
    }
    GetStatus(reply:) -> {
      let working = option.is_some(state.task)
      process.send(reply, terminal.Status(working:, head: 0))
      actor.continue(state)
    }
    GetTurns(reply:, offset:) -> {
      let pending = case state.task {
        Some(#(_, segment)) if offset <= state.finished -> [
          Turn(segment.code, None),
        ]
        _ -> []
      }
      // History is newest first; fold only the requested suffix back into order.
      list.take(state.history, state.finished - offset)
      |> list.fold(pending, fn(turns, entry) { [turn(entry), ..turns] })
      |> process.send(reply, _)
      actor.continue(state)
    }
    Completed(task:, receipt:) -> {
      case state.task {
        Some(#(terminal.Task(pid:, env:, k:, cached: _), segment))
          if pid == task
        -> {
          let state = Worker(..state, task: None)
          let state =
            terminal.receipt_to_value(receipt)
            |> block.resume(env, k)
            |> loop(state.context, segment)
            |> advance(state, segment)
          actor.continue(state)
        }
        _ -> actor.continue(state)
      }
    }
    Halt(reply:) -> {
      let state = case state.task {
        Some(#(_, segment)) ->
          finish(
            history.Aborted("halted"),
            Worker(..state, task: None),
            segment,
          )
        None -> state
      }
      // Zero as no particular traking in ephemeral
      process.send(reply, terminal.Status(working: False, head: 0))
      actor.continue(state)
    }
    Wait(reply) ->
      case state.task, state.history {
        Some(_), _ ->
          actor.continue(Worker(..state, waiting: [reply, ..state.waiting]))
        None, [] -> {
          process.send(reply, None)
          actor.continue(state)
        }
        None, [entry, ..] -> {
          process.send(reply, Some(turn(entry)))
          actor.continue(state)
        }
      }
    IdleTimeout(finished) ->
      case state.task {
        // Cancellation can race with delivery of an earlier timeout.
        None if finished == state.finished -> actor.stop()
        _ -> actor.continue(state)
      }
    Stop -> actor.stop()
  }
}

fn turn(entry: Entry) {
  Turn(entry.code, Some(describe(entry.outcome)))
}

fn describe(outcome) {
  case outcome {
    history.Success(value) ->
      Ok(value |> option.map(agent.inspect_result) |> option.unwrap(""))
    history.Exception(debug) -> Error(execute.describe_debug(debug))
    history.Aborted(reason) -> Error(reason)
  }
}

/// Public for creating policies
/// Should be extracted to a version of evaluate on the box
pub fn loop(return, context: Context, segment: Segment) -> Step {
  case return {
    Ok(#(value, scope)) -> Done(value, scope)
    Error(#(reason, meta, env, k) as debug) -> {
      let source.Location(origin, _) = meta
      case reason {
        break.UnhandledEffect(label, input) -> {
          let effect =
            platform.prepare_effect(
              context.policy,
              label,
              input,
              meta,
              resources.dispatch(context.runtime, label, _, meta),
            )
          case effect {
            Ok(effect) -> {
              case effect {
                platform.Resume(value:) ->
                  value
                  |> block.resume(env, k)
                  |> loop(context, segment)
                platform.Mutate(action) -> {
                  let Context(storage:, hub:, box_id:, ..) = context
                  case box.edit_file_latest(storage, hub, box_id, action) {
                    Ok(_revision) -> v.ok(v.unit())
                    Error(reason) -> v.error(v.String(box.describe(reason)))
                  }
                  |> block.resume(env, k)
                  |> loop(context, segment)
                }
                platform.FileSystem(query) -> {
                  let Context(box_id:, ..) = context

                  case box.head(context.storage, box_id) {
                    Ok(#(_, _, root)) -> {
                      case storage.run(context.storage, query(root)) {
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
                  |> loop(context, segment)
                }
                platform.Wait(action) -> Waiting(action, env, k)
                platform.SpawnWasm(input, window) -> {
                  case box.head(context.storage, context.box_id) {
                    Ok(#(_, _, root)) -> {
                      let check = platform.check_file(context.policy, meta)
                      let request =
                        box_session.SpawnWasm(
                          context.storage.blobs,
                          root,
                          input,
                          check,
                          window,
                        )
                      Waiting(terminals.SessionCommand(Some(request)), env, k)
                    }
                    Error(reason) ->
                      block.resume(
                        v.error(v.String(box.describe(reason))),
                        env,
                        k,
                      )
                      |> loop(context, segment)
                  }
                }
                platform.WasiExec(input) ->
                  run_module(context, input, meta)
                  |> wasi_exec.encode
                  |> block.resume(env, k)
                  |> loop(context, segment)
                platform.Secret(name) -> {
                  platform.secret(name, context.storage)
                  |> result.unwrap(v.none())
                  |> block.resume(env, k)
                  |> loop(context, segment)
                }
                platform.Unimplemented -> Failed(debug)
              }
            }
            Error(break) -> Failed(#(break, meta, env, k))
          }
        }
        break.UndefinedReference(ir.Relative(location:)) ->
          case terminal.relative_value(origin, location, segment.cached) {
            Ok(value) ->
              block.resume(value, env, k)
              |> loop(context, segment)
            Error(Nil) -> Failed(debug)
          }
        _ -> Failed(debug)
      }
    }
  }
}

fn run_module(context: Context, input, meta) {
  let Context(storage:, hub:, box_id:, ..) = context
  use #(sequence, _, root) <- result.try(
    box.head(storage, box_id) |> result.map_error(box.describe),
  )
  let check = platform.check_file(context.policy, meta)
  use #(outcome, updated) <- result.try(wasm.run(
    storage.blobs,
    root,
    input,
    wasi_exec.default_limits,
    check,
  ))
  use output <- result.try(outcome)
  case root == updated {
    True -> Ok(output)
    False ->
      box.edit_file_at(storage, hub, box.Pointer(box_id, sequence), fn(_) {
        mfs.Done(Ok(updated))
      })
      |> result.map_error(box.describe)
      |> result.replace(output)
  }
}

fn finish(outcome, state: Worker, segment: Segment) {
  let Segment(code:, source:, cached: _, effects:) = segment

  let entry = Entry(code:, outcome:, effects:, source:)
  let history = [entry, ..state.history]
  // TODO probably should add monitors but not a problem untill many waiters of very long running processes.
  list.each(state.waiting, process.send(_, Some(turn(entry))))
  let _ = process.cancel_timer(state.idle_timer)
  let finished = state.finished + 1
  let idle_timer = schedule_idle_timeout(state.self, finished)
  let context =
    Context(..state.context, runtime: resources.close(state.context.runtime))
  Worker(..state, context:, history:, finished:, waiting: [], idle_timer:)
}

pub fn check(context: Context, scope, code) {
  let Context(storage: storage, box_id:, ..) = context
  use source <- result.try(terminal.parse_source(code))
  use #(_, _, root) <- result.try(
    box.head(storage, box_id)
    |> result.map_error(terminal.BoxError),
  )
  let inference =
    analysis.repl_context(scope, source.1)
    |> infer.with_effects(interface.types(policy.interfaces(context.policy)))
  use cached <- result.try(terminal.check_block(
    source,
    inference,
    root,
    storage,
  ))
  Ok(Segment(code:, source:, cached:, effects: []))
}

/// Evaluation stops when it finishes or waits on an action.
pub type Step {
  Done(
    value: Option(state.Value(source.Location)),
    scope: List(#(String, state.Value(source.Location))),
  )
  Failed(debug: state.Debug(source.Location))
  Waiting(
    action: terminals.Action,
    env: state.Env(source.Location),
    k: state.Stack(source.Location),
  )
}

fn advance(step, state: Worker, segment: Segment) -> Worker {
  case step {
    Done(value, scope) -> {
      let state = Worker(..state, scope:)
      history.Success(value)
      |> finish(state, segment)
    }
    Failed(debug) -> history.Exception(debug) |> finish(state, segment)
    Waiting(action, env, k) -> {
      let #(pid, runtime) =
        terminal.run_action(
          action,
          state.context.runtime,
          state.self,
          Completed,
        )
      let context = Context(..state.context, runtime:)
      let task = terminal.Task(pid:, env:, k:, cached: segment.cached)
      Worker(..state, context:, task: Some(#(task, segment)))
    }
  }
}

fn schedule_idle_timeout(worker, finished) {
  process.send_after(worker, 30 * 60_000, IdleTimeout(finished))
}
