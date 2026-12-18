//// Standalone actor adapter and embeddable terminal. Only do_action
//// needs access to the box, policy and secrets.

import cloud/compute/box
import cloud/compute/execute
import cloud/compute/platform
import cloud/compute/terminal
import cloud/storage
import cloud/storage/data/terminals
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
import gleam/result
import morph/analysis
import ogre/origin
import overlay/agent
import reki
import simplifile
import touch_grass/interface
import touch_grass/policy
import touch_grass/source
import unixfs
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
  _id: String,
  box_id: String,
  context: storage.Context,
  hub: origin.Origin,
  policy: execute.Policy,
) -> Result(actor.Started(process.Subject(Message)), actor.StartError) {
  actor.new_with_initialiser(2000, fn(self) {
    let state =
      Worker(
        self,
        Config(context, hub, box_id, policy),
        [],
        None,
        [],
        0,
        [],
        schedule_idle_timeout(self, 0),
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

pub type Config {
  Config(
    context: storage.Context,
    hub: origin.Origin,
    box_id: String,
    policy: execute.Policy,
  )
}

pub type Scope =
  state.Scope(source.Location)

type Cache =
  dict.Dict(List(unixfs.Segment), cache.Module(source.Location))

type Value =
  state.Value(source.Location)

/// The continuation retains only this evaluation. Hosts keep the last
/// successful scope until Done, so dropping a pending step halts evaluation.
pub type Step {
  Rejected(terminal.Error)
  Done(Scope, Result(String, String))
  Pending(Action)
}

pub type Reply {
  Checked(Result(#(ir.Node(source.Location), Cache), terminal.Error))
  Performed(Result(Value, state.Reason(source.Location)))
}

pub type Action {
  Check(scope: Scope, code: String)
  Perform(
    label: String,
    input: Value,
    meta: source.Location,
    scope: Scope,
    cached: Cache,
    env: state.Env(source.Location),
    k: state.Stack(source.Location),
  )
}

pub type Response {
  Immediate(Reply)
  Deferred(terminals.Action)
}

pub fn submit(scope: Scope, code: String) -> Step {
  Pending(Check(scope, code))
}

pub fn update(step: Step, reply: Reply) -> Step {
  case step, reply {
    Pending(Check(..)), Checked(Error(e)) -> Rejected(e)
    Pending(Check(scope, _)), Checked(Ok(#(source, cached))) ->
      evaluate(block.execute(source, scope), scope, cached)
    Pending(Perform(scope:, cached:, env:, k:, ..)), Performed(Ok(value)) ->
      evaluate(block.resume(value, env, k), scope, cached)
    Pending(Perform(scope:, meta:, env:, k:, ..)), Performed(Error(reason)) ->
      Done(scope, Error(execute.describe_debug(#(reason, meta, env, k))))
    _, _ -> step
  }
}

fn evaluate(return, scope, cached) {
  case return {
    Ok(#(value, next)) ->
      Done(
        next,
        Ok(value |> option.map(agent.inspect_result) |> option.unwrap("")),
      )
    Error(#(break.UnhandledEffect(label, input), meta, env, k)) ->
      Pending(Perform(label, input, meta, scope, cached, env, k))
    Error(
      #(
        break.UndefinedReference(ir.Relative(location:)),
        source.Location(origin, _),
        env,
        k,
      ) as debug,
    ) ->
      case terminal.relative_value(origin, location, cached) {
        Ok(value) -> evaluate(block.resume(value, env, k), scope, cached)
        Error(Nil) -> Done(scope, Error(execute.describe_debug(debug)))
      }
    Error(debug) -> Done(scope, Error(execute.describe_debug(debug)))
  }
}

pub fn do_action(config: Config, action: Action) -> Response {
  let Config(context:, hub:, box_id:, policy:) = config
  case action {
    Check(scope, code) -> {
      let checked = {
        use source <- result.try(terminal.parse_source(code))
        use #(_, _, root) <- result.try(
          box.head(context, box_id) |> result.map_error(terminal.BoxError),
        )
        let inference =
          analysis.repl_context(scope, source.1)
          |> infer.with_effects(interface.types(policy.interfaces(policy)))
        use cached <- result.map(terminal.check_block(
          source,
          inference,
          root,
          context,
        ))
        #(source, cached)
      }
      Immediate(Checked(checked))
    }
    Perform(label, input, meta, ..) ->
      case platform.prepare_effect(policy, label, input, meta) {
        Error(reason) -> Immediate(Performed(Error(reason)))
        Ok(platform.Unimplemented) ->
          Immediate(Performed(Error(break.UnhandledEffect(label, input))))
        Ok(platform.Wait(action)) -> Deferred(action)
        Ok(platform.Resume(value)) -> immediate(value)
        Ok(platform.Secret(name)) ->
          platform.secret(name, context) |> result.unwrap(v.none()) |> immediate
        Ok(platform.Mutate(action)) -> {
          case box.edit_file_latest(context, hub, box_id, action) {
            Ok(_) -> v.ok(v.unit())
            Error(reason) -> v.error(v.String(box.describe(reason)))
          }
          |> immediate
        }
        Ok(platform.FileSystem(query)) -> {
          case box.head(context, box_id) {
            Ok(#(_, _, root)) ->
              case storage.run(context, query(root)) {
                Ok(Ok(value)) -> v.ok(value)
                Ok(Error(reason)) ->
                  v.error(v.String(simplifile.describe_error(reason)))
                Error(_) -> v.error(v.String("failed to access file system"))
              }
            Error(reason) -> v.error(v.String(box.describe(reason)))
          }
          |> immediate
        }
      }
  }
}

fn immediate(value) {
  Immediate(Performed(Ok(value)))
}

pub fn received(receipt) {
  Performed(Ok(terminal.receipt_to_value(receipt)))
}

type Worker {
  Worker(
    self: process.Subject(Message),
    config: Config,
    scope: Scope,
    task: Option(#(process.Pid, String, Step)),
    history: List(Turn),
    finished: Int,
    waiting: List(process.Subject(Option(Turn))),
    idle_timer: process.Timer,
  )
}

fn drive(worker: Worker, code, step) {
  case step {
    Rejected(e) -> #(worker, Error(e))
    Done(scope, result) -> #(
      finish(Worker(..worker, scope:), Turn(code, Some(result))),
      Ok(0),
    )
    Pending(action) -> {
      case do_action(worker.config, action) {
        Immediate(reply) -> drive(worker, code, update(step, reply))
        Deferred(effect) -> {
          let self = worker.self
          let pid =
            process.spawn(fn() { terminal.run_action(effect, self, Completed) })
          #(Worker(..worker, task: Some(#(pid, code, step))), Ok(0))
        }
      }
    }
  }
}

fn handle(w: Worker, message: Message) {
  case message {
    SubmitCode(reply, _, code) -> {
      let #(w, result) = case w.task {
        None -> drive(w, code, submit(w.scope, code))
        Some(_) -> #(w, Error(terminal.Busy))
      }
      process.send(reply, result)
      actor.continue(w)
    }
    GetStatus(reply) -> {
      process.send(reply, terminal.Status(option.is_some(w.task), 0))
      actor.continue(w)
    }
    GetTurns(reply, offset) -> {
      let pending = case w.task {
        Some(#(_, code, _)) if offset <= w.finished -> [Turn(code, None)]
        _ -> []
      }
      list.take(w.history, w.finished - offset)
      |> list.fold(pending, fn(turns, turn) { [turn, ..turns] })
      |> process.send(reply, _)
      actor.continue(w)
    }
    Completed(pid, receipt) ->
      case w.task {
        Some(#(key, code, step)) if key == pid -> {
          let next = update(step, received(receipt))
          actor.continue(drive(Worker(..w, task: None), code, next).0)
        }
        _ -> actor.continue(w)
      }
    Halt(reply) -> {
      let w = case w.task {
        Some(#(_, code, _)) -> finish(w, Turn(code, Some(Error("halted"))))
        None -> w
      }
      process.send(reply, terminal.Status(False, 0))
      actor.continue(w)
    }
    Wait(reply) ->
      case w.task {
        Some(_) -> actor.continue(Worker(..w, waiting: [reply, ..w.waiting]))
        None -> {
          process.send(reply, list.first(w.history) |> option.from_result)
          actor.continue(w)
        }
      }
    IdleTimeout(n) ->
      case w.task {
        None if n == w.finished -> actor.stop()
        _ -> actor.continue(w)
      }
    Stop -> actor.stop()
  }
}

fn finish(w: Worker, turn) {
  list.each(w.waiting, process.send(_, Some(turn)))
  let _ = process.cancel_timer(w.idle_timer)
  let finished = w.finished + 1
  Worker(
    ..w,
    task: None,
    history: [turn, ..w.history],
    finished:,
    waiting: [],
    idle_timer: schedule_idle_timeout(w.self, finished),
  )
}

fn schedule_idle_timeout(worker, finished) {
  process.send_after(worker, 30 * 60_000, IdleTimeout(finished))
}
