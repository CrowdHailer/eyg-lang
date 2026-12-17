//// A chat with an llm about a box, it lives in memory until its worker or the service stops.
////
//// Each chat has a worker that keeps its messages and replies to one message at a time,
//// a message sent while the chat is replying is rejected.
//// The reply is made from a process of the worker, see `cloud/assistance/agent`,
//// the completion is streamed and what has arrived of it is in the chat's status.

import cloud/assistance
import cloud/assistance/agent
import cloud/compute/box
import cloud/compute/terminal
import cloud/storage
import gleam/erlang/process.{type Pid, type Subject}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import overlay/llm/chat
import overlay/llm/provider
import overlay/llm/tool
import reki
import youid/uuid

/// Workers are registered under the organisation and box they can access.
pub type Registry =
  reki.Registry(#(String, String, String), Message)

/// Whether the chat is replying, the text of the completion streamed so far,
/// and why the last reply failed, if it did.
pub type Status {
  Status(replying: Bool, streaming: Option(String), failure: Option(String))
}

pub type Message {
  Send(reply: Subject(Result(Nil, terminal.Error)), message: String)
  GetStatus(reply: Subject(Status))
  GetMessages(reply: Subject(List(chat.Message(tool.Call))), offset: Int)
  /// Reply with the text of the llm's last reply once the chat has replied, or why it failed.
  Wait(reply: Subject(Result(String, String)))
  Updated(task: Pid, event: agent.Event)
  Finished(task: Pid, result: Result(Nil, String))
}

/// Start a chat about the box with the model of the organisation's llm provider named `provider`.
pub fn start(
  registry: Registry,
  box_id: String,
  provider: String,
  model: String,
  context: storage.Context,
) -> Result(String, terminal.Error) {
  use _ <- result.try(
    box.latest(context, box_id) |> result.map_error(terminal.BoxError),
  )
  use _ <- result.try(
    assistance.llm(context, provider, model)
    |> result.map_error(fn(reason) { terminal.BoxError(box.Invalid([reason])) }),
  )
  let chat_id = uuid.v4_string()
  reki.lookup_or_start(
    registry,
    #(context.organisation, box_id, chat_id),
    fn(_) {
      actor.new_with_initialiser(2000, fn(self) {
        let state =
          Worker(
            self:,
            provider:,
            model:,
            context:,
            history: [],
            task: None,
            streaming: None,
            failure: None,
            waiting: [],
          )
        Ok(actor.initialised(state) |> actor.returning(self))
      })
      |> actor.on_message(handle)
      |> actor.start
    },
  )
  |> result.map_error(terminal.WorkerNotStarted)
  |> result.replace(chat_id)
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

/// Send a message, the chat replies to it from a process of its own.
pub fn send(registry, organisation, chat_id, message) {
  use result <- result.try(call(
    registry,
    organisation,
    chat_id,
    Send(_, message),
    5000,
  ))
  result
}

pub fn status(registry, organisation, chat_id) {
  call(registry, organisation, chat_id, GetStatus, 5000)
}

/// The messages of the chat, oldest first, skipping the first `offset`.
pub fn messages(registry, organisation, chat_id, offset) {
  call(registry, organisation, chat_id, GetMessages(_, offset), 5000)
}

/// The text of the llm's last reply once the chat has replied, waiting up to `timeout` milliseconds.
pub fn wait(registry, organisation, chat_id, timeout) {
  call(registry, organisation, chat_id, Wait, timeout)
}

fn call(registry: Registry, organisation, chat_id, message, timeout) {
  use worker <- result.try(
    list.find_map(reki.to_list(registry), fn(entry) {
      let #(#(org, _, id), worker) = entry
      case org == organisation && id == chat_id {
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

pub type Worker {
  Worker(
    self: Subject(Message),
    // The name of the organisation's provider, its key is read for each reply.
    provider: String,
    model: String,
    context: storage.Context,
    // The messages of the chat, oldest first.
    history: chat.History,
    // The process replying.
    task: Option(Pid),
    // The text of the completion streamed so far.
    streaming: Option(String),
    failure: Option(String),
    // Callers waiting for the chat to reply.
    waiting: List(Subject(Result(String, String))),
  )
}

pub fn handle(state: Worker, message: Message) {
  case message {
    Send(reply:, message:) ->
      case state.task {
        Some(_) -> {
          process.send(reply, Error(terminal.Busy))
          actor.continue(state)
        }
        None -> {
          process.send(reply, Ok(Nil))
          let history =
            list.append(state.history, [chat.UserMessage(message, [])])
          actor.continue(reply_to(Worker(..state, history:, failure: None)))
        }
      }
    GetStatus(reply:) -> {
      process.send(reply, status_of(state))
      actor.continue(state)
    }
    GetMessages(reply:, offset:) -> {
      process.send(reply, list.drop(state.history, offset))
      actor.continue(state)
    }
    Wait(reply:) ->
      case state.task {
        Some(_) ->
          actor.continue(Worker(..state, waiting: [reply, ..state.waiting]))
        None -> {
          process.send(reply, outcome(state))
          actor.continue(state)
        }
      }
    Updated(task:, event:) ->
      case state.task == Some(task) {
        True -> actor.continue(update(state, event))
        False -> actor.continue(state)
      }
    Finished(task:, result:) ->
      case state.task == Some(task) {
        True -> actor.continue(finish(state, result))
        False -> actor.continue(state)
      }
  }
}

fn update(state: Worker, event) {
  case event {
    agent.Streamed(completion) ->
      Worker(..state, streaming: Some(completion.content))
    agent.Added(message) ->
      Worker(
        ..state,
        history: list.append(state.history, [message]),
        streaming: None,
      )
  }
}

fn status_of(state: Worker) {
  Status(option.is_some(state.task), state.streaming, state.failure)
}

// What the llm is told about the chat.
fn llm_context() {
  provider.Context(
    system_prompt: "You are chatting with a member of an organisation about one of its boxes of EYG code.",
    tools: [],
  )
}

// Reply from a process of the worker.
fn reply_to(state: Worker) {
  let Worker(self:, provider:, model:, context:, history:, ..) = state
  let pid =
    process.spawn(fn() {
      let task = process.self()
      let update = fn(event) { process.send(self, Updated(task, event)) }
      let result = {
        use llm <- result.try(assistance.llm(context, provider, model))
        agent.reply(llm, llm_context(), history, update)
      }
      process.send(self, Finished(task, result))
    })
  Worker(..state, task: Some(pid))
}

fn finish(state: Worker, result) {
  let failure = case result {
    Ok(Nil) -> None
    Error(reason) -> Some(reason)
  }
  let waiting = state.waiting
  let state =
    Worker(..state, task: None, streaming: None, failure:, waiting: [])
  list.each(waiting, process.send(_, outcome(state)))
  state
}

fn outcome(state: Worker) {
  case state.failure, list.last(state.history) {
    Some(reason), _ -> Error(reason)
    None, Ok(chat.AssistantMessage(text:, ..)) -> Ok(text)
    None, _ -> Error("nothing was sent")
  }
}
