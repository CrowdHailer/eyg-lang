//// One owner per (organisation, box, session) holds the chat. Each action
//// is performed by a short-lived worker so the mailbox stays available while
//// a request blocks. Workers are monitored, not linked: a crashed worker
//// fails its request and the session carries on.

import cloud/compute/ephemeral
import cloud/compute/terminal
import eyg/analysis/type_/binding/debug
import gleam/dict.{type Dict}
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/string
import overlay/agent
import overlay/chat
import overlay/llm/chat as llm
import overlay/llm/tool
import reki

pub type Completion =
  llm.Completion(tool.Call)

/// A model calls emit for each streamed delta, then returns the complete
/// authoritative completion.
pub type Model =
  fn(llm.History, fn(Completion) -> Nil) -> Result(Completion, String)

pub type Registry =
  reki.Registry(#(String, String, String), Message)

pub type Handle =
  process.Subject(Message)

pub type Status {
  Ready
  Running
  Failed(reason: String)
}

/// A count of the completed messages a reader has, from one owner.
/// Every owner, including one restored after a restart, has a new epoch.
pub type Cursor {
  Cursor(epoch: Int, index: Int)
}

/// Read from the beginning.
pub const start = Cursor(0, 0)

/// `history` holds the completed messages after the reader's cursor and
/// `run` the messages of the run in progress, both oldest first.
/// When `replace` is true the cursor was from another owner, history starts
/// from the beginning and replaces what the reader has.
/// `partial` is the completion streaming for the current turn.
pub type Page {
  Page(
    cursor: Cursor,
    replace: Bool,
    history: List(llm.Message(tool.Call)),
    run: List(llm.Message(tool.Call)),
    partial: Option(Completion),
    status: Status,
    steering: List(String),
    follow_ups: List(String),
  )
}

type Request {
  Prompt(String)
  FollowUp(String)
  Abort
}

pub opaque type Message {
  Input(Request, process.Subject(Bool))
  Poll(Cursor, process.Subject(Page))
  Streamed(Int, Completion)
  Generated(Int, Result(Completion, String))
  Evaluated(process.Pid, ephemeral.Reply)
  WorkerDown(process.Down)
  Stop
}

type Task {
  Fetching(ref: Int)
  Evaluating(ref: Int, step: ephemeral.Step)
}

type State {
  State(
    self: Handle,
    epoch: Int,
    config: ephemeral.Config,
    model: Model,
    chat: chat.Chat,
    partial: Option(#(Int, Completion)),
    tasks: Dict(process.Pid, #(process.Monitor, Task)),
  )
}

/// The loader is lazy so an existing owner never reloads its history.
/// The first open fixes the configuration and model for the session.
pub fn open(
  registry: Registry,
  id: String,
  config: ephemeral.Config,
  model: Model,
  load: fn() -> Result(chat.Chat, String),
) {
  reki.lookup_or_start(
    registry,
    #(config.context.organisation, config.box_id, id),
    fn(_) {
      actor.new_with_initialiser(5000, fn(self) {
        case load() {
          Ok(loaded) -> {
            let selector =
              process.new_selector()
              |> process.select(self)
              |> process.select_monitors(WorkerDown)
            let epoch = int.random(1_000_000_000) + 1
            State(self, epoch, config, model, loaded, None, dict.new())
            |> actor.initialised
            |> actor.selecting(selector)
            |> actor.returning(self)
            |> Ok
          }
          Error(reason) -> Error(reason)
        }
      })
      |> actor.on_message(handle)
      |> actor.start
    },
  )
}

/// Start a run, or steer the one in progress.
pub fn prompt(owner, text) {
  input(owner, Prompt(text))
}

/// Wait until the agent would stop, or start a run if there is none.
pub fn follow_up(owner, text) {
  input(owner, FollowUp(text))
}

/// Stop the run in progress, returns False if there was none.
pub fn abort(owner) {
  input(owner, Abort)
}

pub fn close(owner) {
  process.send(owner, Stop)
}

fn input(owner, request) {
  process.call(owner, 5000, Input(request, _))
}

/// Read what happened after `cursor`.
/// Start from `start` and replace the cursor with the page's.
pub fn poll(owner, cursor) {
  process.call(owner, 5000, Poll(cursor, _))
}

fn handle(w: State, msg: Message) {
  case msg {
    Stop -> {
      cancel(w)
      actor.stop()
    }
    Poll(cursor, reply) -> {
      process.send(reply, page(w, cursor))
      actor.continue(w)
    }
    Input(request, reply) -> {
      let #(w, accepted) = case request {
        Prompt(text) -> send(w, chat.prompt(w.chat, text))
        FollowUp(text) -> send(w, chat.follow_up(w.chat, text))
        Abort ->
          case w.chat.status {
            chat.Ready -> #(w, False)
            chat.Running(..) | chat.Failed(..) -> {
              let w = cancel(w)
              #(State(..w, chat: chat.abort(w.chat), partial: None), True)
            }
          }
      }
      process.send(reply, accepted)
      actor.continue(w)
    }
    Streamed(ref, chunk) ->
      case w.partial {
        Some(#(r, partial)) if r == ref -> {
          let partial = llm.append_chunks(partial, [chunk])
          actor.continue(State(..w, partial: Some(#(ref, partial))))
        }
        _ -> actor.continue(w)
      }
    Generated(ref, result) -> {
      let w =
        State(
          ..w,
          tasks: dict.filter(w.tasks, fn(_, task) { task.1 != Fetching(ref) }),
        )
      let w = case w.partial {
        Some(#(r, _)) if r == ref -> State(..w, partial: None)
        _ -> w
      }
      let #(conversation, actions) = chat.from_llm(w.chat, ref, result)
      actor.continue(perform(State(..w, chat: conversation), actions))
    }
    Evaluated(pid, reply) ->
      case dict.get(w.tasks, pid) {
        Ok(#(monitor, Evaluating(ref, step))) -> {
          process.demonitor_process(monitor)
          let w = State(..w, tasks: dict.delete(w.tasks, pid))
          actor.continue(drive(w, ref, ephemeral.update(step, reply)))
        }
        _ -> actor.continue(w)
      }
    // A worker that exits normally may have scheduled its reply for later.
    WorkerDown(process.ProcessDown(reason: process.Normal, ..))
    | WorkerDown(process.PortDown(..)) -> actor.continue(w)
    WorkerDown(process.ProcessDown(pid:, reason:, ..)) ->
      case dict.get(w.tasks, pid) {
        Ok(#(_, task)) -> {
          let w = State(..w, tasks: dict.delete(w.tasks, pid))
          let crash = "Crashed: " <> string.inspect(reason)
          let #(conversation, actions) = case task {
            Fetching(ref) -> chat.from_llm(w.chat, ref, Error(crash))
            Evaluating(ref, _) -> chat.from_evaluation(w.chat, ref, crash)
          }
          actor.continue(perform(State(..w, chat: conversation), actions))
        }
        Error(Nil) -> actor.continue(w)
      }
  }
}

fn send(w: State, sent) {
  case sent {
    Ok(#(conversation, actions)) -> #(
      perform(State(..w, chat: conversation), actions),
      True,
    )
    Error(Nil) -> #(w, False)
  }
}

fn page(w: State, cursor: Cursor) {
  let completed = list.length(w.chat.history)
  let replace = cursor.epoch != w.epoch
  let index = case replace {
    True -> 0
    False -> cursor.index
  }
  let history =
    list.take(w.chat.history, completed - index)
    |> list.reverse
  let messages = chat.messages(w.chat)
  let run =
    list.take(messages, list.length(messages) - completed)
    |> list.reverse
  let status = case w.chat.status {
    chat.Ready -> Ready
    chat.Running(..) -> Running
    chat.Failed(reason:, ..) -> Failed(reason)
  }
  Page(
    cursor: Cursor(w.epoch, completed),
    replace:,
    history:,
    run:,
    partial: option.map(w.partial, fn(partial) { partial.1 }),
    status:,
    steering: chat.steering(w.chat),
    follow_ups: chat.follow_ups(w.chat),
  )
}

fn cancel(w: State) {
  dict.each(w.tasks, fn(pid, task) {
    process.demonitor_process(task.0)
    process.kill(pid)
  })
  State(..w, tasks: dict.new())
}

fn perform(w: State, actions) {
  list.fold(actions, w, fn(w, action) {
    case action {
      agent.CompleteAfter(ref:, thread:) -> {
        let State(self:, model:, ..) = w
        let pid =
          process.spawn_unlinked(fn() {
            let result =
              model(thread, fn(chunk) {
                process.send(self, Streamed(ref, chunk))
              })
            process.send(self, Generated(ref, result))
          })
        State(..w, partial: Some(#(ref, llm.fresh())))
        |> watch(pid, Fetching(ref))
      }
      // Each call is evaluated in a fresh scope, calls of a batch run in parallel.
      agent.ExecuteCode(ref:, source:) ->
        drive(w, ref, ephemeral.submit([], source))
    }
  })
}

fn watch(w: State, pid, task) {
  let monitor = process.monitor(pid)
  State(..w, tasks: dict.insert(w.tasks, pid, #(monitor, task)))
}

fn drive(w: State, ref, step) {
  case step {
    ephemeral.Done(_scope, result) -> {
      let text = case result {
        Ok(text) | Error(text) -> text
      }
      evaluated(w, ref, text)
    }
    ephemeral.Rejected(reason) -> evaluated(w, ref, describe(reason))
    ephemeral.Pending(action) -> {
      let State(self:, config:, ..) = w
      let pid =
        process.spawn_unlinked(fn() {
          case ephemeral.do_action(config, action) {
            ephemeral.Immediate(reply) ->
              process.send(self, Evaluated(process.self(), reply))
            ephemeral.Deferred(effect) ->
              terminal.run_action(effect, self, fn(pid, receipt) {
                Evaluated(pid, ephemeral.received(receipt))
              })
          }
        })
      watch(w, pid, Evaluating(ref, step))
    }
  }
}

fn evaluated(w: State, ref, text) {
  let #(conversation, actions) = chat.from_evaluation(w.chat, ref, text)
  perform(State(..w, chat: conversation), actions)
}

fn describe(reason) {
  case reason {
    terminal.SyntaxError(reason) -> reason
    terminal.TypeErrors(errors) ->
      list.map(errors, fn(e) { debug.render_reason(e.1) })
      |> string.join("\n")
    terminal.BoxError(reason) -> "Box unavailable: " <> string.inspect(reason)
    _ -> "Terminal unavailable"
  }
}
