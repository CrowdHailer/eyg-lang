//// One owner per (organisation, box, session). A worker only performs the
//// outstanding action. The mailbox stays available while a request blocks.

import cloud/compute/ephemeral
import cloud/compute/terminal
import cloud/overlay
import eyg/analysis/type_/binding/debug
import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/string
import midas/continuation
import overlay/agent
import overlay/langfuse
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/tool
import overlay/session as s
import reki

pub type Completion =
  chat.Completion(tool.Call)

pub type Model =
  fn(chat.History, fn(Completion) -> Nil) -> Result(Completion, String)

/// Adapt an existing non-streaming cloud provider. Streaming drivers call
/// emit for each delta, then return the complete authoritative message.
pub fn model(config: overlay.Session) -> Model {
  fn(history, _) {
    provider.completion(
      config.llm,
      config.provider_context,
      history,
      fn(request) { continuation.return(config.fetch(request)) },
    )(fn(x) { x })
  }
}

pub type Registry =
  reki.Registry(#(String, String, String), Message)

pub type Handle =
  process.Subject(Message)

pub type Page {
  Page(
    state: s.SessionState,
    steering: List(String),
    follow_up: List(String),
    cursor: s.Cursor,
    items: List(s.Item),
  )
}

pub opaque type Message {
  Input(s.Message, process.Subject(Bool))
  Poll(s.Cursor, Bool, process.Subject(Page))
  Generated(s.Message)
  Evaluated(process.Pid, ephemeral.Reply)
  Stop
}

type Task {
  Fetching(process.Pid)
  Evaluating(process.Pid, Int, ephemeral.Step)
}

type State {
  State(
    self: Handle,
    config: ephemeral.Config,
    model: Model,
    agent: s.Session,
    scope: ephemeral.Scope,
    task: Option(Task),
  )
}

/// The initializer is lazy so an existing owner never reloads the journal.
pub fn open(
  registry: Registry,
  id: String,
  config: ephemeral.Config,
  model: Model,
  load: fn() -> Result(s.Session, String),
) {
  reki.lookup_or_start(
    registry,
    #(config.context.organisation, config.box_id, id),
    fn(_) {
      actor.new_with_initialiser(5000, fn(self) {
        case load() {
          Ok(agent) -> {
            let #(agent, _) = s.update(agent, s.Recover, langfuse.now())
            Ok(
              actor.initialised(State(self, config, model, agent, [], None))
              |> actor.returning(self),
            )
          }
          Error(reason) -> Error(reason)
        }
      })
      |> actor.on_message(handle)
      |> actor.start
    },
  )
}

pub fn prompt(owner, text) {
  input(owner, s.Prompt(text))
}

pub fn enqueue(owner, queue, text) {
  input(owner, s.Enqueue(queue, text))
}

pub fn abort(owner) {
  input(owner, s.Abort)
}

pub fn close(owner) {
  process.send(owner, Stop)
}

fn input(owner, message) {
  process.call(owner, 5000, Input(message, _))
}

pub fn poll(owner, cursor, streaming) {
  process.call(owner, 5000, Poll(cursor, streaming, _))
}

fn handle(w: State, msg: Message) {
  case msg {
    Stop -> {
      cancel(w.task)
      actor.stop()
    }
    Poll(cursor, streaming, reply) -> {
      let #(cursor, items) = s.poll(w.agent, cursor, streaming)
      process.send(
        reply,
        Page(
          s.state(w.agent),
          s.pending(w.agent, s.Steering),
          s.pending(w.agent, s.FollowUp),
          cursor,
          items,
        ),
      )
      actor.continue(w)
    }
    Input(message, reply) -> {
      let accepted = case s.state(w.agent), message {
        s.Idle, s.Prompt(_)
        | s.Running(_), s.Enqueue(..)
        | s.Running(_), s.Abort
        -> True
        _, _ -> False
      }
      let w = case message {
        s.Abort -> {
          cancel(w.task)
          State(..w, task: None)
        }
        _ -> w
      }
      let w = advance(w, message)
      process.send(reply, accepted)
      actor.continue(w)
    }
    Generated(message) -> actor.continue(advance(w, message))
    Evaluated(pid, reply) ->
      case w.task {
        Some(Evaluating(key, request, step)) if key == pid ->
          actor.continue(drive(w, request, ephemeral.update(step, reply)))
        _ -> actor.continue(w)
      }
  }
}

fn cancel(task) {
  case task {
    None -> Nil
    Some(Fetching(pid)) | Some(Evaluating(pid, _, _)) -> {
      process.unlink(pid)
      process.kill(pid)
    }
  }
}

fn advance(w: State, message) {
  let #(agent, action) = s.update(w.agent, message, langfuse.now())
  let w = State(..w, agent:)
  case action, s.state(agent) {
    _, s.Idle -> State(..w, task: None)
    None, _ -> w
    Some(s.Fetch(id)), _ -> {
      let State(self:, model:, ..) = w
      let history = s.history(agent)
      let pid =
        process.spawn(fn() {
          let result =
            model(history, fn(chunk) {
              process.send(self, Generated(s.Chunk(id, chunk)))
            })
          process.send(self, Generated(s.Completed(id, result)))
        })
      State(..w, task: Some(Fetching(pid)))
    }
    Some(s.Execute(key, call)), _ -> {
      let tool.FunctionCall(name, args) = call.function
      case agent.cast_tool_call(name, args) {
        Error(reason) ->
          respond(w, key, agent.describe_failure(reason, name, args))
        Ok(agent.Run(code)) -> drive(w, key, ephemeral.submit(w.scope, code))
      }
    }
  }
}

fn respond(w, key, text) {
  advance(w, s.Returned(key, tool.Return(agent.tool_result_text(text), [])))
}

fn drive(w: State, key, step) {
  case step {
    ephemeral.Done(scope, result) -> {
      let text = case result {
        Ok(text) | Error(text) -> text
      }
      respond(State(..w, scope:), key, text)
    }
    ephemeral.Rejected(reason) -> {
      let text = case reason {
        terminal.SyntaxError(reason) -> reason
        terminal.TypeErrors(errors) ->
          list.map(errors, fn(e) { debug.render_reason(e.1) })
          |> string.join("\n")
        _ -> "Terminal unavailable"
      }
      respond(w, key, text)
    }
    ephemeral.Pending(action) -> {
      let State(self:, config:, ..) = w
      let pid =
        process.spawn(fn() {
          case ephemeral.do_action(config, action) {
            ephemeral.Immediate(reply) ->
              process.send(self, Evaluated(process.self(), reply))
            ephemeral.Deferred(effect) ->
              terminal.run_action(effect, self, fn(pid, receipt) {
                Evaluated(pid, ephemeral.received(receipt))
              })
          }
        })
      State(..w, task: Some(Evaluating(pid, key, step)))
    }
  }
}
